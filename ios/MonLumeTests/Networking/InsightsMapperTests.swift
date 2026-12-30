import XCTest
@testable import MonLume

final class InsightsMapperTests: XCTestCase {
    func overview(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> OverviewDTO {
        var o = try Fixture.object("overview.response"); edit(&o)
        return try JSONDecoder().decode(OverviewDTO.self, from: try Fixture.bytes(o))
    }

    func testAccountMapsSyncStateAndCapabilities() throws {
        let a = InsightsMapper.account(try Fixture.decode(MeDTO.self, "me.response"))
        XCTAssertEqual(a.userID, "test-alice-0001"); XCTAssertEqual(a.lifecycle, .active)
        XCTAssertEqual(a.syncState, .enabled); XCTAssertTrue(a.syncEnabled)
        XCTAssertTrue(a.supports(.costOfCredit)); XCTAssertFalse(a.supports(.planPreview))
        XCTAssertEqual(a.requiredConsentVersion, 1)
    }

    func testBobStyleAccountIsNotSyncEnabledAndUnknownStatesArePreserved() throws {
        var m = try Fixture.object("me.response")
        var sync = m["sync"] as! [String: Any]; sync["state"] = "not_enrolled"; sync["consentVersion"] = NSNull(); sync["consentUpdatedAt"] = NSNull(); m["sync"] = sync
        var caps = m["capabilities"] as! [String: Bool]; caps.removeValue(forKey: "overview"); m["capabilities"] = caps
        let a = InsightsMapper.account(try JSONDecoder().decode(MeDTO.self, from: try Fixture.bytes(m)))
        XCTAssertEqual(a.syncState, .notEnrolled); XCTAssertFalse(a.syncEnabled); XCTAssertNil(a.consentVersion)
        XCTAssertFalse(a.supports(.overview))                                // absent capability means unsupported
        XCTAssertEqual(InsightsMapper.syncState("paused"), .unknown("paused"))
        XCTAssertEqual(InsightsMapper.lifecycle("frozen"), .unknown("frozen"))
    }

    func testOverviewPreservesPartialDataAndProvenance() throws {
        let o = try InsightsMapper.overview(try overview())
        XCTAssertFalse(o.isComplete); XCTAssertEqual(o.warnings.map(\.code), ["CARD_EXPOSURE_INCOMPLETE"])
        XCTAssertEqual(o.warnings.first?.recordIDs, ["card-aurora-addon"])
        XCTAssertEqual(o.cash.total, Money(paise: 28_500_000)); XCTAssertEqual(o.cash.accounts.first?.provenance, .manual)
        XCTAssertEqual(o.cards.knownExposure, Money(paise: 11_450_000)); XCTAssertFalse(o.cards.isComplete)
        let aurora = try XCTUnwrap(o.cards.items.first { $0.cardID == "card-aurora" })
        XCTAssertEqual(aurora.exposure, Money(paise: 11_450_000)); XCTAssertEqual(aurora.creditLimit, Money(paise: 30_000_000))
        XCTAssertEqual(aurora.pending, Money(paise: 150_000)); XCTAssertEqual(aurora.estimatedUtilizationBps, 3817)
        XCTAssertEqual(aurora.issuerReconciliation, .unavailable)
        let addon = try XCTUnwrap(o.cards.items.first { $0.cardID == "card-aurora-addon" })
        XCTAssertNil(addon.exposure)                                         // unknown, not zero
        XCTAssertEqual(addon.knownPart, .zero); XCTAssertFalse(addon.isComplete); XCTAssertEqual(addon.missingComponents.count, 3)
        XCTAssertNil(o.cards.limitGroups.first?.exposure); XCTAssertEqual(o.cards.limitGroups.first?.cardIDs.count, 2)
        XCTAssertEqual(o.investments.holdings.first?.xirrBps, 798); XCTAssertEqual(o.investments.holdings.first?.value, Money(paise: 17_250_000))
        XCTAssertEqual(o.netWorth.netWorth, Money(paise: -10_700_000)); XCTAssertFalse(o.netWorth.isTrueTotal)
        XCTAssertEqual(o.nonCardLoansOutstanding, Money(paise: 45_000_000)); XCTAssertEqual(o.cardLinkedLoanCount, 1)
    }

    func testOverviewRejectsInconsistentNetWorthAndNonINR() throws {
        let bad = try overview { o in var nw = o["netWorth"] as! [String: Any]; nw["netWorthMinor"] = "1"; o["netWorth"] = nw }
        XCTAssertThrowsError(try InsightsMapper.overview(bad)) { XCTAssertEqual($0 as? InsightsMappingError, .inconsistentTotals("netWorth")) }
        let usd = try overview { $0["reportingCurrency"] = "USD" }
        XCTAssertThrowsError(try InsightsMapper.overview(usd)) { XCTAssertEqual($0 as? InsightsMappingError, .unsupportedCurrency("USD")) }
    }

    func testUnknownProvenanceMapsToUnknownNotVerified() {
        XCTAssertEqual(InsightsMapper.provenance(nil), .unknown)
        XCTAssertEqual(InsightsMapper.provenance("mystery"), .unknown)
        XCTAssertEqual(InsightsMapper.provenance("verified"), .verified)
    }

    func testChargesAuditMapsToTheExistingAuditSummary() throws {
        let a = try InsightsMapper.chargesAudit(try Fixture.decode(ChargesAuditDTO.self, "charges-audit.response"))
        XCTAssertEqual(a.charges.interest, Money(paise: 82_500)); XCTAssertEqual(a.charges.fees, Money(paise: 59_000))
        XCTAssertEqual(a.charges.taxes, Money(paise: 25_500)); XCTAssertEqual(a.charges.reversals, Money(paise: 59_000))
        XCTAssertEqual(a.charges.net, Money(paise: 108_000)); XCTAssertEqual(a.netCharges, a.charges.net)
        XCTAssertEqual(a.grossCharges, Money(paise: 167_000))
        XCTAssertEqual(a.confirmedPaid, Money(paise: 82_500)); XCTAssertEqual(a.billedNotConfirmedPaid, Money(paise: 84_500))
        XCTAssertEqual(a.chargeRecordIDs, ["ent-fee-1", "ent-int-1", "ent-tax-1"]); XCTAssertEqual(a.reversalRecordIDs, ["ent-rev-1"])
        XCTAssertTrue(a.unverifiedReversalRecordIDs.isEmpty); XCTAssertTrue(a.warnings.isEmpty)
    }

    func testChargesAuditRejectsArithmeticThatDoesNotAddUp() throws {
        var o = try Fixture.object("charges-audit.response"); o["netChargesMinor"] = "107999"
        let dto = try JSONDecoder().decode(ChargesAuditDTO.self, from: try Fixture.bytes(o))
        XCTAssertThrowsError(try InsightsMapper.chargesAudit(dto)) { XCTAssertEqual($0 as? InsightsMappingError, .inconsistentTotals("netCharges")) }
    }

    func testCostOfCreditMapsToExistingEngineTypesAndKeepsIndicators() throws {
        let c = try InsightsMapper.costOfCredit(try Fixture.decode(CostOfCreditDTO.self, "cost-of-credit.response"))
        XCTAssertEqual(c.charges.net, Money(paise: 108_000))
        XCTAssertEqual(c.confirmedPayments, Money(paise: 1_500_000)); XCTAssertEqual(c.outstanding, Money(paise: 3_254_500))
        XCTAssertEqual(c.futureEMIPrincipal, Money(paise: 6_000_000)); XCTAssertFalse(c.futureEMIPrincipalIsComplete)
        XCTAssertEqual(c.cardsWithKnownEMIPrincipal, 1); XCTAssertEqual(c.cardsWithUnknownEMIPrincipal, 1)
        XCTAssertEqual(c.purchases, Money(paise: 1_646_500))
        XCTAssertEqual(c.byCard.first?.cardID, "card-aurora"); XCTAssertEqual(c.byCard.first?.net, Money(paise: 108_000))
        XCTAssertEqual(Set(c.byCategory.map(\.category)), [.financeInterest, .annualFee, .reversal, .gst])
        XCTAssertTrue(c.unrecognisedCategories.isEmpty)
        let bucket = try XCTUnwrap(c.byBucket.first)
        XCTAssertEqual(APIDate(date: bucket.start).string, "2026-12-01"); XCTAssertEqual(bucket.net, Money(paise: 108_000))
        XCTAssertEqual(c.statementCount, 1); XCTAssertEqual(c.duplicatesExcluded, 0); XCTAssertEqual(c.estimatedLineCount, 0)
        XCTAssertTrue(c.excludedCurrencies.isEmpty)
    }

    func testUnrecognisedCategoryIsReportedNotDropped() throws {
        var o = try Fixture.object("cost-of-credit.response")
        var cats = o["byCategory"] as! [[String: Any]]; cats.append(["category": "newKind", "amountMinor": "5", "count": 1]); o["byCategory"] = cats
        let c = try InsightsMapper.costOfCredit(try JSONDecoder().decode(CostOfCreditDTO.self, from: try Fixture.bytes(o)))
        XCTAssertEqual(c.unrecognisedCategories, ["newKind"]); XCTAssertEqual(c.byCategory.count, 4)
        XCTAssertEqual(c.charges.net, Money(paise: 108_000))                  // totals come from the server's charges, untouched
    }

    func testExcludedCurrenciesAreCarriedThrough() throws {
        var o = try Fixture.object("cost-of-credit.response"); o["excludedCurrencies"] = ["USD"]
        let c = try InsightsMapper.costOfCredit(try JSONDecoder().decode(CostOfCreditDTO.self, from: try Fixture.bytes(o)))
        XCTAssertEqual(c.excludedCurrencies, ["USD"])
    }

    func testCostOfCreditRejectsInconsistentCharges() throws {
        var o = try Fixture.object("cost-of-credit.response")
        var ch = o["charges"] as! [String: Any]; ch["netMinor"] = "1"; o["charges"] = ch
        XCTAssertThrowsError(try InsightsMapper.costOfCredit(try JSONDecoder().decode(CostOfCreditDTO.self, from: try Fixture.bytes(o)))) {
            XCTAssertEqual($0 as? InsightsMappingError, .inconsistentTotals("charges.net"))
        }
    }
}

final class InsightsRepositoryTests: XCTestCase {
    func repo(_ steps: [MockTransport.Step]) -> (APIInsightsRepository, MockTransport) {
        let t = MockTransport(steps)
        return (APIInsightsRepository(client: NetTest.client(t, retry: .none)), t)
    }
    func ok(_ fixture: String) throws -> MockTransport.Step { .response(status: 200, body: try Fixture.data(fixture), headers: [:]) }

    func testHealth() async throws {
        let (r, t) = repo([MockTransport.json(200, #"{"status":"ok"}"#)])
        let alive = try await r.health()
        XCTAssertTrue(alive); XCTAssertNil(t.requests[0].value(forHTTPHeaderField: "Authorization"))
    }

    func testSyncNotEnabledBecomesAGracefulState() async throws {
        let (r, _) = repo([.response(status: 403, body: try Fixture.data("error.sync-not-enabled.response"), headers: [:])])
        do { _ = try await r.overview(); XCTFail() } catch { XCTAssertEqual(error as? InsightsError, .syncNotEnabled) }
    }

    func testNotImplementedBecomesFeatureUnavailable() async throws {
        let (r, _) = repo([.response(status: 501, body: try Fixture.data("error.not-implemented.response"), headers: [:])])
        do { _ = try await r.costOfCredit(cardID: nil, from: nil, to: nil, grouping: .month); XCTFail() }
        catch { XCTAssertEqual(error as? InsightsError, .featureUnavailable(.costOfCredit)) }
    }

    func testBadRequestIsRejectedLocallyWithoutANetworkCall() async throws {
        let (r, t) = repo([try ok("charges-audit.response")])
        let from = APIDate("2026-12-31")!, to = APIDate("2026-12-01")!
        do { _ = try await r.chargesAudit(cardID: nil, from: from, to: to); XCTFail() }
        catch { XCTAssertEqual(error as? InsightsError, .api(.validation([APIError.Issue(path: "to", code: "before_from")]))) }
        XCTAssertEqual(t.callCount, 0)
    }

    func testOfflineAndUnauthenticatedAreDistinct() async throws {
        let (r1, _) = repo([.failure(URLError(.notConnectedToInternet))])
        do { _ = try await r1.account(); XCTFail() } catch { XCTAssertEqual(error as? InsightsError, .api(.offline)) }
        let (r2, _) = repo([.response(status: 401, body: try Fixture.data("error.unauthenticated.response"), headers: [:])])
        do { _ = try await r2.account(); XCTFail() } catch { XCTAssertEqual(error as? InsightsError, .api(.unauthenticated)) }
    }

    func testMappingFailureIsReported() async throws {
        var o = try Fixture.object("charges-audit.response"); o["grossChargesMinor"] = "1"
        let (r, _) = repo([.response(status: 200, body: try Fixture.bytes(o), headers: [:])])
        do { _ = try await r.chargesAudit(cardID: "card-aurora", from: APIDate("2026-12-01")!, to: APIDate("2026-12-31")!); XCTFail() }
        catch { XCTAssertEqual(error as? InsightsError, .mapping(.inconsistentTotals("grossCharges"))) }
    }

    func testCancellationIsReportedAsCancelled() async {
        let (r, _) = repo([.suspend])
        let task = Task { try await r.overview() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertEqual(error as? InsightsError, .api(.cancelled)) }
    }
}
