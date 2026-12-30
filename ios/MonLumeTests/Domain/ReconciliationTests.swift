import XCTest
@testable import MonLume

/// Expected values come from tools/gen_demo_statements.py (an independent reference implementation) and are
/// published in contracts/fixtures/golden-expected.json.
final class ReconciliationTests: XCTestCase {
    let seed = DemoSeed.make()
    var statements: [Statement] { seed.statements }
    func R(_ r: Int64) -> Money { .rupees(r) }
    func date(_ y: Int, _ m: Int, _ d: Int) -> Date { DemoSeed.date(y, m, d) }
    func period(_ k: Reconciliation.PeriodFilter.Kind, _ anchor: Date) -> Reconciliation.PeriodFilter {
        var p = Reconciliation.PeriodFilter(); p.kind = k; p.anchor = anchor; return p
    }
    func coc(_ p: Reconciliation.PeriodFilter = Reconciliation.PeriodFilter(), card: String? = nil, g: Reconciliation.Grouping = .month,
             stmts: [Statement]? = nil) -> Reconciliation.CostOfCredit {
        Reconciliation.costOfCredit(statements: stmts ?? statements, cards: seed.cards, period: p, cardID: card, grouping: g)
    }

    // MARK: Golden values

    func testLifetimeGolden() {
        let c = coc()
        XCTAssertEqual(c.charges.interest, R(48_990)); XCTAssertEqual(c.charges.fees, R(10_940))
        XCTAssertEqual(c.charges.taxes, R(8_898)); XCTAssertEqual(c.charges.reversals, R(1_140))
        XCTAssertEqual(c.charges.net, R(67_688))
        XCTAssertEqual(c.confirmedPayments, R(360_000)); XCTAssertEqual(c.purchases, R(391_600))
        XCTAssertEqual(c.statementCount, 11); XCTAssertEqual(c.duplicatesExcluded, 0)
    }

    func testMonthlyGoldenAndTiesToLedger() {
        let dec = coc(period(.month, date(2026, 12, 15)))
        XCTAssertEqual(dec.charges.net, R(28_460))
        XCTAssertEqual(dec.charges.net, Calculators.audit(seed.entries).net)        // statements agree with the ledger fixture
        XCTAssertEqual(dec.charges.fees, R(6_800)); XCTAssertEqual(dec.confirmedPayments, R(95_000))
        XCTAssertEqual(dec.purchases, R(159_100))
        let nov = coc(period(.month, date(2026, 11, 15)))
        XCTAssertEqual(nov.charges.net, R(18_253)); XCTAssertEqual(nov.charges.interest, R(15_050))
        XCTAssertEqual(nov.charges.fees, R(1_000)); XCTAssertEqual(nov.charges.taxes, R(2_203))
    }

    func testQuarterYearCustomLifetimeAgree() {
        let q4 = coc(period(.quarter, date(2026, 11, 3))), yr = coc(period(.year, date(2026, 6, 1)))
        XCTAssertEqual(q4.charges.net, R(67_688)); XCTAssertEqual(yr.charges.net, R(67_688))
        XCTAssertEqual(coc(period(.quarter, date(2026, 7, 1))).charges.net, .zero)        // Q3: no statements
        XCTAssertEqual(coc(period(.year, date(2025, 6, 1))).charges.net, .zero)
        var custom = Reconciliation.PeriodFilter(); custom.kind = .custom
        custom.customStart = date(2026, 10, 1); custom.customEnd = date(2026, 11, 25)     // end day is inclusive
        XCTAssertEqual(coc(custom).charges.net, R(67_688 - 28_460))
        custom.customStart = date(2026, 11, 25); custom.customEnd = date(2026, 10, 1)     // reversed order tolerated
        XCTAssertEqual(coc(custom).charges.net, R(67_688 - 28_460))
    }

    func testCardAndCategoryBreakdownsSumToTotal() {
        let c = coc()
        XCTAssertEqual(c.byCard.map(\.net).total(), c.charges.net)
        let signed = c.byCategory.map { $0.category == .reversal ? -$0.amount : $0.amount }.total()
        XCTAssertEqual(signed, c.charges.net)
        XCTAssertEqual(coc(card: "card-aurora").charges.net, R(24_225))
        XCTAssertEqual(c.byCard.first { $0.cardID == "card-aurora" }!.net, R(24_225))
        XCTAssertEqual(c.byCategory.first { $0.category == .financeInterest }!.amount, R(48_990))
        XCTAssertEqual(c.byCategory.first { $0.category == .lateFee }!.amount, R(1_000))
    }

    func testGroupingBuckets() {
        XCTAssertEqual(coc(g: .month).byBucket.count, 3)
        XCTAssertEqual(coc(g: .quarter).byBucket.count, 1)
        XCTAssertEqual(coc(g: .year).byBucket.count, 1)
        XCTAssertEqual(coc(g: .quarter).byBucket[0].net, R(67_688))
        XCTAssertEqual(coc(g: .month).byBucket.map(\.net).total(), R(67_688))
        XCTAssertEqual(coc(g: .month).byBucket.last!.net, R(28_460))
    }

    // MARK: Reconciliation status

    func testStatusesMatchFixtureDesign() {
        let r = Dictionary(uniqueKeysWithValues: Reconciliation.reconcile(statements).map { ($0.statementID, $0) })
        for id in ["stmt-aurora-202610", "stmt-aurora-202611", "stmt-aurora-202612", "stmt-horizon-202610", "stmt-horizon-202611",
                   "stmt-horizon-202612", "stmt-orbit-202612", "stmt-atlas-202610"] {
            XCTAssertEqual(r[id]?.status, .reconciled, id)
        }
        XCTAssertEqual(r["stmt-orbit-202611"]?.status, .mismatch)
        XCTAssertEqual(r["stmt-orbit-202611"]?.closingDifference, R(1_500))
        XCTAssertEqual(r["stmt-orbit-202610"]?.status, .estimated)
        XCTAssertEqual(r["stmt-orbit-202610"]?.estimatedLineCount, 1)
        XCTAssertEqual(r["stmt-atlas-202612"]?.status, .missingStatement)
        XCTAssertEqual(r["stmt-atlas-202612"]?.missingMonthsBefore, 1)
        XCTAssertEqual(r["stmt-atlas-202612"]?.gapDifference, R(7_300))
        XCTAssertNil(r["stmt-atlas-202612"]?.openingDifference)       // continuity can't be tested across a gap
        XCTAssertEqual(coc().needsReviewCount, 3)
        XCTAssertEqual(coc().missingStatementCount, 1)
    }

    func testDecemberClosingsTieToCardBalances() {
        for s in statements where s.id.hasSuffix("202612") {
            XCTAssertEqual(s.printedClosingBalance, seed.cards.first { $0.id == s.cardID }!.remainingBilled, s.id)
        }
    }

    func testDecemberChargeLinesMirrorLedgerEntries() {
        let lines = Dictionary(uniqueKeysWithValues: statements.flatMap(\.lines).map { ($0.id, $0) })
        for e in seed.entries where e.kind.isCharge {
            let l = lines[e.id]
            XCTAssertNotNil(l, e.id)
            XCTAssertEqual(l?.amount, e.amount, e.id)
            XCTAssertEqual(l?.category.chargeGroup?.rawValue, e.kind == .fee ? "fees" : (e.kind == .tax ? "taxes" : (e.kind == .interest ? "interest" : "reversals")))
        }
    }

    func testMismatchIsNeverSmoothedOver() {
        var s = statements
        let i = s.firstIndex { $0.id == "stmt-aurora-202612" }!
        s[i].printedClosingBalance = s[i].printedClosingBalance + R(1)
        let r = Reconciliation.reconcile(s).first { $0.statementID == "stmt-aurora-202612" }!
        XCTAssertEqual(r.status, .mismatch); XCTAssertEqual(r.closingDifference, R(1))
        XCTAssertEqual(s[i].lines.count, statements[i].lines.count)          // original lines untouched
    }

    func testContinuityBreakDetected() {
        var s = statements
        let i = s.firstIndex { $0.id == "stmt-aurora-202611" }!
        s[i].openingBalance = s[i].openingBalance + R(500); s[i].printedClosingBalance = s[i].printedClosingBalance + R(500)
        let r = Reconciliation.reconcile(s).first { $0.statementID == "stmt-aurora-202611" }!
        XCTAssertEqual(r.status, .continuityBreak); XCTAssertEqual(r.openingDifference, R(500))
    }

    // MARK: No double counting

    func testEMIConversionIsNeutralAndPurchaseCountsOnce() {
        let aurora = statements.first { $0.id == "stmt-aurora-202612" }!
        let t = Reconciliation.totals(for: aurora)
        XCTAssertEqual(t.emiConversions, R(45_000))
        XCTAssertEqual(t.purchases, R(83_000))                                  // 24,000 + 14,000 + 45,000, once
        XCTAssertEqual(t.computedClosing, aurora.printedClosingBalance)
        // Instalment principal is a balance movement, not spend and not a cost of credit.
        let h = Reconciliation.totals(for: statements.first { $0.id == "stmt-horizon-202612" }!)
        XCTAssertEqual(h.emiInstalments, R(21_000)); XCTAssertEqual(h.purchases, R(14_000))
    }

    func testOpeningBalanceCarriedForwardIsNotCounted() {
        var s = statements
        let i = s.firstIndex { $0.id == "stmt-horizon-202611" }!
        s[i].openingBalance = s[i].openingBalance + R(100_000)
        let c = coc(stmts: s)
        XCTAssertEqual(c.charges.net, R(67_688)); XCTAssertEqual(c.purchases, R(391_600))
    }

    func testSameTransactionOnTwoStatementsCountsOnce() {
        let base = statements.first { $0.id == "stmt-horizon-202612" }!
        var overlap = base
        overlap.id = "stmt-horizon-overlap"; overlap.periodEnd = base.periodEnd.addingTimeInterval(86_400)
        overlap.lines = base.lines.map { var l = $0; l.statementID = overlap.id; return l }
        let c = coc(stmts: statements + [overlap])
        XCTAssertEqual(c.duplicatesExcluded, base.lines.count)
        XCTAssertEqual(c.charges.net, R(67_688)); XCTAssertEqual(c.confirmedPayments, R(360_000))
    }

    func testIdenticalLinesInsideOneStatementAreBothKept() {
        let d = date(2026, 12, 1)
        func line(_ id: String) -> StatementLine {
            StatementLine(id: id, statementID: "s1", cardID: "c1", date: d, title: "Late fee", amount: R(500), direction: .debit,
                          category: .lateFee, provenance: .verified, sourceRef: "p1", linkedLineID: nil)
        }
        let s = Statement(id: "s1", cardID: "c1", periodStart: d, periodEnd: d, dueDate: nil, openingBalance: .zero,
                          printedClosingBalance: R(1_000), sourceID: "x", provenance: .verified, lines: [line("a"), line("b")])
        let c = coc(stmts: [s])
        XCTAssertEqual(c.charges.fees, R(1_000)); XCTAssertEqual(c.duplicatesExcluded, 0)
    }

    func testPaymentsAreNotAllocated() {
        // Adding a payment changes confirmed payments and the balance, but never interest, fees or taxes.
        var s = statements
        let i = s.firstIndex { $0.id == "stmt-atlas-202612" }!
        let extra = StatementLine(id: "extra-pay", statementID: s[i].id, cardID: s[i].cardID, date: s[i].periodEnd, title: "Payment",
                                  amount: R(10_000), direction: .credit, category: .payment, provenance: .verified, sourceRef: "p9", linkedLineID: nil)
        s[i].lines.append(extra)
        let c = coc(stmts: s)
        XCTAssertEqual(c.confirmedPayments, R(370_000)); XCTAssertEqual(c.charges.net, R(67_688))
    }

    func testOutstandingAndFutureEMIAreSeparateFromCharges() {
        let c = coc()
        XCTAssertEqual(c.outstanding, R(110_000 + 42_000 + 38_000 + 44_900))
        XCTAssertEqual(c.futureEMIPrincipal, R(394_000))
        XCTAssertNotEqual(c.outstanding, c.charges.net)
    }

    // MARK: Period filter mechanics

    func testPeriodLabelsAndShifting() {
        XCTAssertEqual(period(.quarter, date(2026, 11, 3)).label, "Q4 2026")
        XCTAssertEqual(period(.year, date(2026, 3, 3)).label, "2026")
        let p = period(.month, date(2026, 12, 15))
        XCTAssertEqual(p.shifted(-1).interval?.start, period(.month, date(2026, 11, 15)).interval?.start)
        XCTAssertEqual(period(.quarter, date(2026, 11, 3)).shifted(-1).label, "Q3 2026")
        XCTAssertNil(Reconciliation.PeriodFilter().interval)                    // lifetime
        XCTAssertTrue(Reconciliation.PeriodFilter().contains(date(1999, 1, 1)))
    }

    func testEmptyInputIsSafe() {
        let c = Reconciliation.costOfCredit(statements: [], cards: [], period: Reconciliation.PeriodFilter())
        XCTAssertEqual(c.charges.net, .zero); XCTAssertEqual(c.statementCount, 0); XCTAssertTrue(c.byBucket.isEmpty)
        XCTAssertTrue(Reconciliation.reconcile([]).isEmpty)
    }

    func testOldSavedDemoStateGetsStatements() throws {
        var d = seed; d.statements = []
        let data = try JSONEncoder().encode(PersistedState(hasOnboarded: true, isDemo: true, data: d, prefs: Preferences()))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ml-\(UUID().uuidString).json")
        try data.write(to: url)
        let store = AppStore(repo: FileRepository(url: url, legacyURL: nil))
        XCTAssertEqual(store.data.statements.count, 11)
        XCTAssertNotNil(store.source("src-aurora-1026"))
        try? FileManager.default.removeItem(at: url)
    }

    func testEqualAmountsKeepAFixedOrder() {
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        let categories: [StatementCategory] = [.reversal, .annualFee, .gst, .financeInterest, .lateFee]
        func cost() -> Reconciliation.CostOfCredit {
            let statements = ["c2", "c1", "c3"].map { c in
                Statement(id: "s-\(c)", cardID: c, periodStart: day, periodEnd: day, dueDate: nil, openingBalance: .zero, printedClosingBalance: .zero, sourceID: "s", provenance: .manual,
                          lines: categories.enumerated().map { i, k in
                              StatementLine(id: "\(c)-\(i)", statementID: "s-\(c)", cardID: c, date: day, title: "\(k.rawValue)", amount: .rupees(5), direction: k == .reversal ? .credit : .debit,
                                            category: k, provenance: .manual, sourceRef: "", linkedLineID: nil)
                          })
            }
            return Reconciliation.costOfCredit(statements: statements, cards: [], period: Reconciliation.PeriodFilter())
        }
        for _ in 0..<50 {
            XCTAssertEqual(cost().byCard.map(\.cardID), ["c1", "c2", "c3"])
            XCTAssertEqual(cost().byCategory.map(\.category.rawValue), categories.map(\.rawValue).sorted())
        }
    }
}
