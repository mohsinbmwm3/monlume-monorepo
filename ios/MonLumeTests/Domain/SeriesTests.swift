import XCTest
@testable import MonLume

final class SeriesTests: XCTestCase {
    let seed = DemoSeed.make()

    func testHistoryEndsAtLiveNetWorthAndIsSorted() {
        let h = Calculators.history(seed)
        XCTAssertEqual(h.count, 7)
        XCTAssertTrue(h.last!.isLive)
        XCTAssertEqual(h.last!.netWorth, .rupees(2_088_000))
        XCTAssertEqual(h.last!.portfolio, .rupees(2_475_000))
        XCTAssertEqual(h.last!.portfolioCost, .rupees(2_100_000))
        XCTAssertEqual(h.map(\.date), h.map(\.date).sorted())
        XCTAssertEqual(h.first!.netWorth, .rupees(1_960_000))
    }

    func testNoStoredHistoryMeansNoSeries() {
        var d = seed; d.snapshots = []
        XCTAssertTrue(Calculators.history(d).isEmpty)       // never a single invented point
        XCTAssertTrue(Calculators.history(.empty).isEmpty)
    }

    func testLiveValueTracksEdits() {
        let store = AppStore(repo: MemoryRepository()); store.startDemo()
        store.updateCash(.rupees(385_000))
        XCTAssertEqual(Calculators.history(store.data).last!.netWorth, .rupees(2_188_000))
    }

    func testClipAndChange() {
        let h = Calculators.history(seed)
        XCTAssertEqual(Calculators.clip(h, months: nil).count, 7)
        let three = Calculators.clip(h, months: 3)
        XCTAssertTrue(three.contains { $0.isLive })
        XCTAssertTrue(three.count < 7 && three.count >= 3)
        let c = Calculators.netWorthChange(h)!
        XCTAssertEqual(c.amount, .rupees(128_000))
        XCTAssertEqual(c.percent!, 6.53, accuracy: 0.01)
        XCTAssertNil(Calculators.netWorthChange([h[0]]))
    }

    func testAllocationSumsToHundred() {
        let a = Calculators.allocation(seed.holdings)
        XCTAssertEqual(a.map(\.percent).reduce(0, +), 100, accuracy: 0.001)
        XCTAssertEqual(a.first!.name, "Equity")
        XCTAssertEqual(a.first!.percent, 72.73, accuracy: 0.01)
        XCTAssertTrue(Calculators.allocation([]).isEmpty)
    }

    func testUtilizationBandsAndDays() {
        XCTAssertEqual(Calculators.UtilizationBand.of(29.9), .low)
        XCTAssertEqual(Calculators.UtilizationBand.of(30), .moderate)
        XCTAssertEqual(Calculators.UtilizationBand.of(70), .high)
        XCTAssertEqual(Calculators.daysUntil(DemoSeed.date(2027, 1, 8), from: seed.asOf), 9)
        XCTAssertEqual(Calculators.daysUntil(DemoSeed.date(2026, 12, 28), from: seed.asOf), -2)
    }

    func testOldSavedStateWithoutSnapshotsStillLoads() throws {
        var d = seed; d.snapshots = []
        let data = try JSONEncoder().encode(d)
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj.removeValue(forKey: "snapshots")
        let stripped = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try JSONDecoder().decode(FinanceData.self, from: stripped)
        XCTAssertTrue(decoded.snapshots.isEmpty)
        XCTAssertEqual(decoded.cards.count, 4)
    }

    func testSaveSnapshotReplacesSameDay() {
        let store = AppStore(repo: MemoryRepository()); store.startEmpty()
        store.updateCash(.rupees(1_000))
        store.saveSnapshot(); store.saveSnapshot()
        XCTAssertEqual(store.data.snapshots.count, 1)
    }

    func testHideBalancesMasksEveryDisplayPath() {
        let store = AppStore(repo: MemoryRepository()); store.startDemo()
        XCTAssertNotEqual(store.display(.rupees(100)), AppStore.mask)
        var p = store.prefs; p.hideBalances = true; store.setPrefs(p)
        XCTAssertEqual(store.display(.rupees(285_000)), AppStore.mask)
        XCTAssertEqual(store.display(.rupees(285_000), .abbreviated), AppStore.mask)
        XCTAssertEqual(store.spoken(.rupees(285_000)), "Balance hidden")
    }
}

final class ChartDomainTests: XCTestCase {
    func testDomainCoversValuesAndIsFinite() {
        let d = Calculators.yDomain([1_960_000, 2_088_000, 2_064_000])
        XCTAssertLessThan(d.lowerBound, 1_960_000)
        XCTAssertGreaterThan(d.upperBound, 2_088_000)
        XCTAssertTrue(d.lowerBound.isFinite && d.upperBound.isFinite)
    }

    func testDomainHandlesEmptyFlatSingleNegativeAndNonFinite() {
        XCTAssertEqual(Calculators.yDomain([]), 0...1)
        let flat = Calculators.yDomain([500, 500, 500]); XCTAssertLessThan(flat.lowerBound, flat.upperBound)
        let one = Calculators.yDomain([42]); XCTAssertLessThan(one.lowerBound, 42); XCTAssertGreaterThan(one.upperBound, 42)
        let neg = Calculators.yDomain([-300, -100]); XCTAssertLessThan(neg.lowerBound, -300); XCTAssertGreaterThan(neg.upperBound, -100)
        let bad = Calculators.yDomain([.nan, .infinity, 10, 20]); XCTAssertTrue(bad.lowerBound.isFinite && bad.upperBound.isFinite)
        XCTAssertEqual(Calculators.yDomain([.nan]), 0...1)
    }

    func testPeriodChangeFollowsSelectedRange() {
        let h = Calculators.history(DemoSeed.make())
        let all = Calculators.netWorthChange(Calculators.clip(h, months: nil))!
        let three = Calculators.netWorthChange(Calculators.clip(h, months: 3))!
        XCTAssertEqual(all.since, h.first!.date)
        XCTAssertGreaterThan(three.since, all.since)          // 3M baseline is later than "All"
        XCTAssertEqual(three.amount, .rupees(2_088_000) - three_baseline(h, three.since))
    }

    private func three_baseline(_ h: [Calculators.SeriesPoint], _ d: Date) -> Money { h.first { $0.date == d }!.netWorth }
}
