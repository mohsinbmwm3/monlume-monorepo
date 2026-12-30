import XCTest
@testable import MonLume

final class CalculatorTests: XCTestCase {
    let seed = DemoSeed.make()

    func testExposureAndUtilization() {
        XCTAssertEqual(Calculators.totalExposure(seed.cards), .rupees(672_000))
        XCTAssertEqual(Calculators.totalKnownLimit(seed.cards), .rupees(1_560_000))
        let u = Calculators.utilization(exposure: .rupees(672_000), limit: .rupees(1_560_000))!
        XCTAssertEqual(u, 43.08, accuracy: 0.01)
        let h = seed.cards.first { $0.id == "card-horizon" }!
        XCTAssertEqual(Calculators.utilization(exposure: h.exposure, limit: h.limit)!, 91.39, accuracy: 0.01)
    }

    func testUnknownOrZeroLimitIsUnknown() {
        XCTAssertNil(Calculators.utilization(exposure: .rupees(100), limit: nil))
        XCTAssertNil(Calculators.utilization(exposure: .rupees(100), limit: .zero))
        var cards = seed.cards; cards[0].limit = nil
        XCTAssertNil(Calculators.totalKnownLimit(cards))
    }

    func testAuditNet() {
        let a = Calculators.audit(seed.entries)
        XCTAssertEqual(a.interest, .rupees(17_840))
        XCTAssertEqual(a.fees, .rupees(6_800))
        XCTAssertEqual(a.taxes, .rupees(4_960))
        XCTAssertEqual(a.reversals, .rupees(1_140))
        XCTAssertEqual(a.net, .rupees(28_460))
    }

    func testFutureEMIPrincipalTiesToPlans() {
        for c in seed.cards {
            let sum = seed.emiPlans.filter { $0.cardID == c.id }.map(\.remainingPrincipal).total()
            XCTAssertEqual(sum, c.futureEMIPrincipal, c.name)
        }
        XCTAssertTrue(seed.emiPlans.allSatisfy { $0.closureQuote == nil })   // no default exact quote
    }

    func testPaymentIsTransferAppliedOnce() {
        var d = seed
        let spendingBefore = d.entries.filter { $0.kind == .purchase }.map(\.amount).total()
        XCTAssertTrue(Calculators.applyPayment(.rupees(40_000), toCard: "card-aurora", in: &d))
        XCTAssertEqual(d.cash, .rupees(245_000))
        XCTAssertEqual(d.cards[0].remainingBilled, .rupees(70_000))
        XCTAssertEqual(Calculators.totalExposure(d.cards), .rupees(632_000))
        XCTAssertEqual(d.entries.filter { $0.kind == .purchase }.map(\.amount).total(), spendingBefore)
    }

    func testInvalidPaymentsRejected() {
        var d = seed
        XCTAssertFalse(Calculators.applyPayment(.zero, toCard: "card-aurora", in: &d))
        XCTAssertFalse(Calculators.applyPayment(.rupees(9_999_999), toCard: "card-aurora", in: &d))
        XCTAssertFalse(Calculators.applyPayment(.rupees(200_000), toCard: "card-aurora", in: &d))  // exceeds billed+unbilled
        XCTAssertFalse(Calculators.applyPayment(.rupees(1), toCard: "missing", in: &d))
        XCTAssertEqual(d.cash, .rupees(285_000))
        XCTAssertEqual(d.cards[0].remainingBilled, .rupees(110_000))
    }

    func testEMIFormulas() {
        XCTAssertEqual(Calculators.emiPayment(principal: 12_000, annualRatePercent: 0, months: 12)!, 1_000, accuracy: 0.0001)
        XCTAssertEqual(Calculators.emiPayment(principal: 100_000, annualRatePercent: 12, months: 12)!, 8_884.88, accuracy: 0.01)
        XCTAssertNil(Calculators.emiPayment(principal: 0, annualRatePercent: 12, months: 12))
        XCTAssertNil(Calculators.emiPayment(principal: 1, annualRatePercent: -1, months: 12))
        XCTAssertNil(Calculators.emiPayment(principal: 1, annualRatePercent: 5, months: 0))
    }

    func testNegativeSavingAllowed() {
        var p = seed.emiPlans.first { $0.id == "emi-atlas" }!      // zero rate: nothing to save
        p.closureQuote = .rupees(25_000)
        let a = Calculators.analyse(p)!
        XCTAssertEqual(a.remainingInterest, .zero)
        XCTAssertEqual(a.estimatedSaving, .rupees(-5_000))
    }

    func testAmortizationEndsAtZero() {
        let rows = Calculators.amortization(principal: 100_000, annualRatePercent: 18, months: 12)
        XCTAssertEqual(rows.count, 12)
        XCTAssertLessThan(abs(rows.last!.balance.paise), 200)
    }

    func testFundingScenario() {
        let f = Calculators.funding(cash: seed.cash, exposure: .rupees(672_000), plan: seed.plan)
        XCTAssertEqual(f.projectedFunds, .rupees(771_000))
        XCTAssertEqual(f.difference, .rupees(99_000))
        let n = Calculators.funding(cash: seed.cash, exposure: .rupees(672_000), plan: seed.plan, includeBonus: false)
        XCTAssertEqual(n.projectedFunds, .rupees(471_000))
        XCTAssertEqual(n.difference, .rupees(-201_000))
        XCTAssertTrue(n.isShortfall)
    }

    func testPortfolioAndNetWorth() {
        let p = Calculators.portfolio(seed.holdings)
        XCTAssertEqual(p.value, .rupees(2_475_000))
        XCTAssertEqual(p.cost, .rupees(2_100_000))
        XCTAssertEqual(p.gain, .rupees(375_000))
        XCTAssertEqual(p.absoluteReturnPercent!, 17.86, accuracy: 0.01)
        XCTAssertEqual(Calculators.netWorth(seed).known, .rupees(2_088_000))
    }

    func testXIRR() {
        XCTAssertNil(Calculators.xirr([.init(date: Date(), amount: 100)]))
        XCTAssertNil(Calculators.xirr([.init(date: Date(), amount: -100), .init(date: Date().addingTimeInterval(86_400), amount: -50)]))
        let t0 = DemoSeed.date(2025, 12, 30), t1 = DemoSeed.date(2026, 12, 30)
        let r = Calculators.xirr([.init(date: t0, amount: -100_000), .init(date: t1, amount: 110_000)])!
        XCTAssertEqual(r, 10, accuracy: 0.2)
    }

    func testMoneyFormatting() {
        XCTAssertEqual(MoneyFormat.fullString(.rupees(285_000)), "₹2,85,000")
        XCTAssertEqual(MoneyFormat.abbreviatedString(.rupees(285_000)), "₹2.85L")
        XCTAssertEqual(MoneyFormat.abbreviatedString(.rupees(11_900_000)), "₹1.19Cr")
    }

    func testStorePersistsAndPropagates() {
        let store = AppStore(repo: MemoryRepository())
        store.startDemo()
        XCTAssertEqual(store.exposure, .rupees(672_000))
        XCTAssertTrue(store.recordPayment(.rupees(10_000), cardID: "card-atlas"))
        XCTAssertEqual(store.exposure, .rupees(662_000))
        XCTAssertEqual(store.data.cash, .rupees(275_000))
        store.setClosureQuote(planID: "emi-horizon", quote: .rupees(300_000))
        XCTAssertNotNil(Calculators.analyse(store.data.emiPlans.first { $0.id == "emi-horizon" }!)?.estimatedSaving)
        store.resetDemo()
        XCTAssertEqual(store.exposure, .rupees(672_000))
    }

    func testFileRepositoryRoundTrip() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fp-test-\(UUID().uuidString).json")
        let repo = FileRepository(url: url, legacyURL: nil)
        let s1 = AppStore(repo: repo); s1.startDemo(); s1.recordPayment(.rupees(5_000), cardID: "card-orbit")
        let s2 = AppStore(repo: repo)
        XCTAssertTrue(s2.hasOnboarded)
        XCTAssertEqual(s2.data.cash, .rupees(280_000))
        try? repo.wipe()
    }
}
