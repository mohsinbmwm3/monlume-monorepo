import XCTest
@testable import MonLume

final class RecordMapperTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_798_700_000)

    func testEveryKindInTheSharedContractRoundTripsToIdenticalJSON() throws {
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: Contract.bytes()) as? [String: Any])
        let objects = try XCTUnwrap(raw["records"] as? [[String: Any]]), typed = try Contract.records()
        XCTAssertEqual(Set(typed.map(\.kind)), Set(RecordKind.allCases)); XCTAssertEqual(RecordKind.allCases.count, 15)
        for (o, t) in zip(objects, typed) {
            let mine = try JSONSerialization.jsonObject(with: RecordMapper.canonicalBytes(t.data)) as! NSDictionary
            XCTAssertEqual(mine, o["data"] as? NSDictionary, t.recordId)
            XCTAssertEqual(try WireRecord.decode(kind: t.kind, json: RecordMapper.canonicalBytes(t.data)), t.data)
        }
    }

    /// Server → app → server must change nothing, for every record the app models, and must account for all the others.
    func testApplyingThenMappingBackIsLossless() throws {
        let server = try Contract.keyed()
        var data = FinanceData.empty
        let remote = Set(RecordMapper.apply(server, to: &data))
        let back = RecordMapper.toWire(data, prior: server, now: now)       // without the options: what is there must still not look deleted
        XCTAssertEqual(back.unsyncable, [])
        for (k, rec) in server where !remote.contains(k) { XCTAssertEqual(back.records[k], rec, k) }
        XCTAssertEqual(Set(back.records.keys).union(remote), Set(server.keys))
        XCTAssertEqual(remote, ["correction/corr-aurora-1", "loan/loan-home"])
    }

    func testDomainRecordsSurviveATripThroughTheServerFormat() throws {
        let demo = DemoSeed.make()
        let wire = RecordMapper.toWire(demo, prior: [:], now: now)
        XCTAssertEqual(wire.unsyncable, [])
        var other = FinanceData.empty
        XCTAssertEqual(RecordMapper.apply(wire.records, to: &other), [])
        func byID<T: Identifiable>(_ a: [T]) -> [T.ID: T] { Dictionary(uniqueKeysWithValues: a.map { ($0.id, $0) }) }
        func day(_ d: Date) -> String { APIDate(date: d).string }
        XCTAssertEqual(other.cash, demo.cash); XCTAssertEqual(other.plan, demo.plan)
        XCTAssertEqual(Calculators.totalExposure(other.cards), Calculators.totalExposure(demo.cards))
        XCTAssertEqual(Calculators.portfolio(other.holdings).value, Calculators.portfolio(demo.holdings).value)
        XCTAssertEqual(Set(other.cards.map(\.id)), Set(demo.cards.map(\.id)))
        let entries = byID(other.entries)
        for e in demo.entries {
            let o = try XCTUnwrap(entries[e.id])
            XCTAssertEqual([o.cardID, o.title, o.category, o.sourceID, o.kind.rawValue, o.provenance.rawValue, day(o.date)],
                           [e.cardID, e.title, e.category, e.sourceID, e.kind.rawValue, e.provenance.rawValue, day(e.date)])
            XCTAssertEqual(o.amount, e.amount)
        }
        let statements = byID(other.statements)
        for s in demo.statements {
            let o = try XCTUnwrap(statements[s.id])
            XCTAssertEqual(o.lines.map(\.id), s.lines.map(\.id)); XCTAssertEqual(o.lines.map(\.amount), s.lines.map(\.amount))
            XCTAssertEqual(o.lines.map(\.linkedLineID), s.lines.map(\.linkedLineID)); XCTAssertEqual(o.lines.map(\.sourceRef), s.lines.map(\.sourceRef))
            XCTAssertEqual(o.sourceID, s.sourceID); XCTAssertEqual(o.printedClosingBalance, s.printedClosingBalance)
        }
        XCTAssertEqual(Reconciliation.reconcile(other.statements).map(\.status), Reconciliation.reconcile(demo.statements).map(\.status))
        // And a second trip queues nothing: the format is stable.
        let again = RecordMapper.toWire(other, prior: wire.records, now: now.addingTimeInterval(999))
        for (k, r) in wire.records { XCTAssertEqual(RecordMapper.hash(try XCTUnwrap(again.records[k])), RecordMapper.hash(r), k) }
    }

    func testAmountsStayExactToTheLimitOfTheContract() throws {
        for paise in [Int64(100_000_000_000_000), 99_999_999_999_999, 1, -1, 99, -100_000_000_000_000] {
            var d = FinanceData.empty; d.cash = Money(paise: paise)
            let out = RecordMapper.toWire(d, prior: [:], now: now)
            let rec = try XCTUnwrap(out.records[RecordMapper.key(.balanceSnapshot, RecordMapper.cashBalanceID)])
            var back = FinanceData.empty
            RecordMapper.apply(["balanceSnapshot/\(RecordMapper.cashBalanceID)": try WireRecord.decode(kind: .balanceSnapshot, json: RecordMapper.canonicalBytes(rec))], to: &back)
            XCTAssertEqual(back.cash, d.cash)
        }
        // Beyond it the record stays on the device and is reported, never rounded.
        var d = FinanceData.empty; d.cash = Money(paise: 100_000_000_000_001)
        var m = SyncMetadata(accountID: "a", enabled: true, initialUploadApproved: true, initialChoiceMade: true)
        SyncCapture.capture(data: d, meta: &m)
        XCTAssertEqual(m.unsyncable, ["balanceSnapshot/\(RecordMapper.cashBalanceID)"]); XCTAssertFalse(m.outbox.contains { $0.key.hasPrefix("balance") })
    }

    func testUnknownAmountsAreNeverTurnedIntoZero() throws {
        let server: [String: WireRecord] = [
            "creditCard/c": .creditCard(.init(name: "C", issuer: nil, maskedSuffix: nil, currency: "INR", limitGroupId: nil)),
            "cardSnapshot/s": .cardSnapshot(.init(cardId: "c", currency: "INR", creditLimitMinor: nil, remainingBilledMinor: MinorString(500), postedUnbilledMinor: nil, futureEmiPrincipalMinor: nil,
                                                  pendingMinor: nil, issuerStatedOutstandingMinor: MinorString(900), statementDate: nil, dueDate: nil, asOf: APITimestamp(date: now), provenance: .manual, sourceRef: "p1")),
            "creditCard/bare": .creditCard(.init(name: "Bare", issuer: "X", maskedSuffix: "1111", currency: "INR", limitGroupId: nil)),
            "investmentHolding/h": .investmentHolding(.init(name: "H", assetClass: "Equity", currency: "INR", costMinor: nil, flows: nil, flowsComplete: nil, provenance: .manual)),
            "loan/l": .loan(.init(name: "L", lenderName: nil, cardId: "c", currency: "INR", remainingPrincipalMinor: MinorString(1), annualRateBps: nil, monthsRemaining: nil, closureQuoteMinor: nil,
                                  closureQuoteDate: nil, status: nil, installments: nil, asOf: nil, provenance: .manual)),
        ]
        var d = FinanceData.empty
        RecordMapper.apply(server, to: &d)
        XCTAssertNil(d.cards.first { $0.id == "c" }?.limit); XCTAssertNil(d.emiPlans.first?.closureQuote)
        var back = RecordMapper.toWire(d, prior: server, now: now.addingTimeInterval(60)).records
        XCTAssertEqual(back, server)                                        // nothing invented: no zero amounts, no snapshot for "bare", no valuation for "h"

        // Entering a real amount replaces "unknown", and only that one.
        d.cards[d.cards.firstIndex { $0.id == "c" }!].pending = Money(paise: 42)
        back = RecordMapper.toWire(d, prior: server, now: now).records
        guard case .cardSnapshot(let s)? = back["cardSnapshot/s"] else { return XCTFail() }
        XCTAssertEqual(s.pendingMinor, MinorString(42)); XCTAssertNil(s.postedUnbilledMinor); XCTAssertEqual(s.issuerStatedOutstandingMinor, MinorString(900)); XCTAssertEqual(s.sourceRef, "p1")
    }

    func testOtherCurrenciesArePreservedButNeverAddedToRupeeTotals() {
        let server: [String: WireRecord] = [
            "creditCard/usd": .creditCard(.init(name: "Dollar", issuer: nil, maskedSuffix: nil, currency: "USD", limitGroupId: nil)),
            "cardSnapshot/usd-s": .cardSnapshot(.init(cardId: "usd", currency: "USD", creditLimitMinor: nil, remainingBilledMinor: MinorString(100), postedUnbilledMinor: nil, futureEmiPrincipalMinor: nil,
                                                      pendingMinor: nil, issuerStatedOutstandingMinor: nil, statementDate: nil, dueDate: nil, asOf: APITimestamp(date: now), provenance: .manual, sourceRef: nil)),
            "investmentHolding/eur": .investmentHolding(.init(name: "Euro", assetClass: "Equity", currency: "EUR", costMinor: MinorString(5), flows: nil, flowsComplete: nil, provenance: .manual)),
            "goal/usd-g": .goal(.init(title: "Trip", currency: "USD", targetMinor: MinorString(5), allocatedMinor: nil, targetDate: nil)),
        ]
        var d = FinanceData.empty
        XCTAssertEqual(Set(RecordMapper.apply(server, to: &d)), Set(server.keys))
        XCTAssertTrue(d.cards.isEmpty); XCTAssertTrue(d.holdings.isEmpty); XCTAssertTrue(d.goals.isEmpty)
    }

    func testTheLatestSnapshotIsThePositionWhateverItsID() {
        func snap(_ v: Int64, _ at: TimeInterval) -> WireRecord {
            .cardSnapshot(.init(cardId: "c", currency: "INR", creditLimitMinor: nil, remainingBilledMinor: MinorString(v), postedUnbilledMinor: MinorString(0), futureEmiPrincipalMinor: MinorString(0),
                                pendingMinor: MinorString(0), issuerStatedOutstandingMinor: nil, statementDate: nil, dueDate: nil, asOf: APITimestamp(date: now.addingTimeInterval(at)), provenance: .manual, sourceRef: nil))
        }
        let server: [String: WireRecord] = ["creditCard/c": .creditCard(.init(name: "C", issuer: nil, maskedSuffix: nil, currency: "INR", limitGroupId: nil)),
                                            "cardSnapshot/z-old": snap(1, 0), "cardSnapshot/a-new": snap(2, 60)]
        var d = FinanceData.empty
        XCTAssertEqual(RecordMapper.apply(server, to: &d), ["cardSnapshot/z-old"])
        XCTAssertEqual(d.cards.first?.remainingBilled, Money(paise: 2))
        let back = RecordMapper.toWire(d, prior: server, now: now).records
        XCTAssertNotNil(back["cardSnapshot/a-new"]); XCTAssertNil(back["cardSnapshot/snap-c"])       // no duplicate position
    }

    func testValuationDateAloneIsAnEditAndTimestampsAreStable() {
        XCTAssertEqual(APITimestamp(date: APITimestamp(date: now.addingTimeInterval(0.1239)).date).raw, APITimestamp(date: now.addingTimeInterval(0.1239)).raw)
        func val(_ d: Date) -> WireRecord { .valuationSnapshot(.init(holdingId: "h", valueMinor: MinorString(1), currency: "INR", asOf: APITimestamp(date: d), provenance: .manual, sourceRef: nil)) }
        XCTAssertNotEqual(RecordMapper.hash(val(now)), RecordMapper.hash(val(now.addingTimeInterval(86_400))))
    }

    func testAPristinePlanIsNotData() {
        XCTAssertTrue(RecordMapper.toWire(.empty, prior: [:], now: now).records.isEmpty)
    }

    func testRenamingACardMovesEverythingThatRefersToIt() {
        var d = DemoSeed.make()
        let old = d.statements[0].cardID, entries = d.entries.filter { $0.cardID == old }.count, stmts = d.statements.filter { $0.cardID == old }
        var n = 0
        XCTAssertTrue(d.renameRecord(.creditCard, from: old, to: "new") { n += 1; return "s\(n)" })
        XCTAssertFalse(d.cards.contains { $0.id == old }); XCTAssertEqual(d.entries.filter { $0.cardID == "new" }.count, entries)
        let moved = d.statements.filter { $0.cardID == "new" }
        XCTAssertEqual(moved.count, stmts.count); XCTAssertTrue(Set(moved.map(\.id)).isDisjoint(with: stmts.map(\.id)))
        for s in moved { XCTAssertTrue(s.lines.allSatisfy { $0.cardID == "new" && $0.statementID == s.id }) }
    }
}
