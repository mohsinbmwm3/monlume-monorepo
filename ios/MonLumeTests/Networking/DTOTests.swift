import XCTest
@testable import MonLume

final class WireTypesTests: XCTestCase {
    struct Box: Codable, Equatable { var amountMinor: MinorString }
    func decode(_ json: String) throws -> Box { try JSONDecoder().decode(Box.self, from: Data(json.utf8)) }

    func testMinorStringAcceptsExactlyTheContractPattern() throws {
        for (text, value) in [("0", 0), ("7", 7), ("-250", -250), ("9413000", 9_413_000), ("100000000000000", 100_000_000_000_000),
                              ("-100000000000000", -100_000_000_000_000), ("99999999999999", 99_999_999_999_999)] as [(String, Int64)] {
            XCTAssertEqual(try decode(#"{"amountMinor":"\#(text)"}"#).amountMinor.value, value, text)
        }
    }

    func testMinorStringRejectsEverythingElse() {
        let bad = ["", " 5", "5 ", "007", "+5", "1.0", "1,000", "1e3", "0x10", "--1", "-", "١٢٣", "１２", "100000000000001", "-100000000000001",
                   "9223372036854775807", "99999999999999999999"]
        for text in bad { XCTAssertThrowsError(try decode(#"{"amountMinor":"\#(text)"}"#), text) }
        // A JSON number, null or boolean is not a money string.
        for raw in ["9413000", "94130.00", "null", "true", "[]"] { XCTAssertThrowsError(try decode(#"{"amountMinor":\#(raw)}"#), raw) }
    }

    func testMinorStringEncodesAsExactDecimalString() throws {
        let data = try JSONEncoder().encode(Box(amountMinor: MinorString(Money(paise: 9_413_000))))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"amountMinor":"9413000"}"#)
        let neg = try JSONEncoder().encode(Box(amountMinor: MinorString(-5)))
        XCTAssertEqual(String(decoding: neg, as: UTF8.self), #"{"amountMinor":"-5"}"#)
        XCTAssertThrowsError(try JSONEncoder().encode(Box(amountMinor: MinorString(Money.maxInputPaise + 1))))
    }

    func testMinorStringConvertsToMoneyWithoutLossAboveTwoToThe53() throws {
        let big = try decode(#"{"amountMinor":"99999999999999"}"#)          // > 2^53 / 90, exact in Int64
        XCTAssertEqual(big.amountMinor.money.paise, 99_999_999_999_999)
        XCTAssertEqual(MinorString.parse("9007199254740993"), nil)           // beyond the 10^14 bound, rejected before any conversion
    }

    func testBpsAcceptsStringOrInteger() throws {
        struct B: Codable { var r: BpsValue }
        XCTAssertEqual(try JSONDecoder().decode(B.self, from: Data(#"{"r":"3817"}"#.utf8)).r.value, 3817)
        XCTAssertEqual(try JSONDecoder().decode(B.self, from: Data(#"{"r":3817}"#.utf8)).r.value, 3817)
        XCTAssertThrowsError(try JSONDecoder().decode(B.self, from: Data(#"{"r":"38.5"}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(B.self, from: Data(#"{"r":"x"}"#.utf8)))
    }

    func testTimestampsWithAndWithoutFractionsAndRoundTrip() throws {
        struct T: Codable, Equatable { var t: APITimestamp }
        for text in ["2026-12-30T12:00:00.000Z", "2026-12-30T12:00:00Z"] {
            let v = try JSONDecoder().decode(T.self, from: Data(#"{"t":"\#(text)"}"#.utf8))
            XCTAssertEqual(v.t.date.timeIntervalSince1970, 1_798_632_000, accuracy: 0.001)
            XCTAssertEqual(try JSONDecoder().decode(T.self, from: try JSONEncoder().encode(v)), v)
        }
        for bad in ["2026-12-30", "2026-12-30T12:00:00", "2026-12-30T12:00:00+05:30", "nope", "2026-13-01T00:00:00Z"] {
            XCTAssertThrowsError(try JSONDecoder().decode(T.self, from: Data(#"{"t":"\#(bad)"}"#.utf8)), bad)
        }
    }

    func testAPIDateValidationAndStability() {
        XCTAssertEqual(APIDate("2026-12-31")?.string, "2026-12-31")
        for bad in ["2026-02-30", "2026-13-01", "2026-00-10", "2026-12-32", "26-12-31", "2026/12/31", "2026-1-5", "", "2026-12-31T00:00:00Z"] {
            XCTAssertNil(APIDate(bad), bad)
        }
        XCTAssertNotNil(APIDate("2028-02-29"))                                // leap day
        XCTAssertNil(APIDate("2027-02-29"))
        XCTAssertLessThan(APIDate("2026-12-01")!, APIDate("2026-12-31")!)
        let d = APIDate("2026-12-31")!
        XCTAssertEqual(APIDate(date: d.date), d)                             // noon IST round trip
    }

    func testOpaqueIDRule() {
        XCTAssertTrue(OpaqueID.isValid("card-aurora")); XCTAssertTrue(OpaqueID.isValid("a1._:-x"))
        for bad in ["", "-x", " card", "card id", "x/y", "a&b=c", String(repeating: "a", count: 65)] { XCTAssertFalse(OpaqueID.isValid(bad), bad) }
    }
}

final class DTODecodingTests: XCTestCase {
    func testMeFixtureDecodesAndRoundTrips() throws {
        let me = try Fixture.decode(MeDTO.self, "me.response")
        XCTAssertEqual(me.user.userId, "test-alice-0001")
        XCTAssertEqual(me.sync.state, "enabled"); XCTAssertEqual(me.sync.requiredConsentVersion, 1)
        XCTAssertEqual(me.capabilities["costOfCredit"], true); XCTAssertEqual(me.capabilities["planPreview"], false)
        XCTAssertEqual(me.supportedSchemaVersions, [1]); XCTAssertEqual(me.limits.maxPageSize, 100)
        XCTAssertEqual(try JSONDecoder().decode(MeDTO.self, from: try JSONEncoder().encode(me)), me)
    }

    func testOverviewFixtureKeepsNullsAndPrecision() throws {
        let o = try Fixture.decode(OverviewDTO.self, "overview.response")
        XCTAssertEqual(o.reportingCurrency, "INR"); XCTAssertFalse(o.coverage.complete)
        XCTAssertEqual(o.coverage.warnings.first?.code, "CARD_EXPOSURE_INCOMPLETE")
        XCTAssertEqual(o.cash.totalMinor.value, 28_500_000)
        let aurora = try XCTUnwrap(o.cards.items.first { $0.cardId == "card-aurora" })
        XCTAssertEqual(aurora.exposureMinor?.value, 11_450_000)
        XCTAssertEqual(aurora.estimatedUtilizationBps?.value, 3817)
        XCTAssertNil(aurora.issuerStatedOutstandingMinor)
        let addon = try XCTUnwrap(o.cards.items.first { $0.cardId == "card-aurora-addon" })
        XCTAssertNil(addon.exposureMinor)                                    // unknown stays unknown
        XCTAssertEqual(addon.knownPartMinor.value, 0)
        XCTAssertEqual(addon.missingComponents, ["remainingBilled", "postedUnbilled", "futureEmiPrincipal"])
        XCTAssertEqual(o.netWorth.netWorthMinor.value, -10_700_000); XCTAssertFalse(o.netWorth.isTrueTotal)
        XCTAssertEqual(try JSONDecoder().decode(OverviewDTO.self, from: try JSONEncoder().encode(o)), o)
    }

    func testChargesAuditFixture() throws {
        let a = try Fixture.decode(ChargesAuditDTO.self, "charges-audit.response")
        XCTAssertEqual(a.from.string, "2026-12-01"); XCTAssertEqual(a.to.string, "2026-12-31"); XCTAssertEqual(a.cardId, "card-aurora")
        XCTAssertEqual(a.netChargesMinor.value, 108_000); XCTAssertEqual(a.references.reversals, ["ent-rev-1"])
        XCTAssertEqual(try JSONDecoder().decode(ChargesAuditDTO.self, from: try JSONEncoder().encode(a)), a)
    }

    func testCostOfCreditFixture() throws {
        let c = try Fixture.decode(CostOfCreditDTO.self, "cost-of-credit.response")
        XCTAssertEqual(c.charges.netMinor.value, 108_000); XCTAssertEqual(c.futureEmiPrincipalMinor.value, 6_000_000)
        XCTAssertFalse(c.futureEmiPrincipalComplete); XCTAssertEqual(c.futureEmiPrincipalCompleteness.unknownCards, 1)
        XCTAssertEqual(c.byBucket.first?.start.string, "2026-12-01"); XCTAssertEqual(c.byCategory.count, 4)
        XCTAssertEqual(try JSONDecoder().decode(CostOfCreditDTO.self, from: try JSONEncoder().encode(c)), c)
    }

    func testMoneyAsJSONNumberIsRejectedInEveryResponse() throws {
        var o = try Fixture.object("overview.response")
        var cash = o["cash"] as! [String: Any]; cash["totalMinor"] = 28_500_000; o["cash"] = cash
        XCTAssertThrowsError(try JSONDecoder().decode(OverviewDTO.self, from: try Fixture.bytes(o)))

        var c = try Fixture.object("cost-of-credit.response")
        var ch = c["charges"] as! [String: Any]; ch["netMinor"] = "108000.00"; c["charges"] = ch
        XCTAssertThrowsError(try JSONDecoder().decode(CostOfCreditDTO.self, from: try Fixture.bytes(c)))

        var a = try Fixture.object("charges-audit.response"); a["interestMinor"] = "007"
        XCTAssertThrowsError(try JSONDecoder().decode(ChargesAuditDTO.self, from: try Fixture.bytes(a)))
    }

    func testMissingRequiredFieldIsRejected() throws {
        var c = try Fixture.object("cost-of-credit.response"); c.removeValue(forKey: "outstandingMinor")
        XCTAssertThrowsError(try JSONDecoder().decode(CostOfCreditDTO.self, from: try Fixture.bytes(c)))
    }

    func testUnknownExtraFieldsAreIgnored() throws {
        var m = try Fixture.object("me.response"); m["futureField"] = ["x": 1]
        XCTAssertNoThrow(try JSONDecoder().decode(MeDTO.self, from: try Fixture.bytes(m)))
    }

    func testUnsupportedSchemaVersionIsRejectedByTheEndpoint() throws {
        var m = try Fixture.object("overview.response"); m["schemaVersion"] = 2
        let dto = try JSONDecoder().decode(OverviewDTO.self, from: try Fixture.bytes(m))
        XCTAssertThrowsError(try Endpoints.overview.validate(dto)) { XCTAssertEqual($0 as? APIError, .unsupportedSchema(2)) }
        XCTAssertNoThrow(try Endpoints.overview.validate(try Fixture.decode(OverviewDTO.self, "overview.response")))
    }
}

final class EndpointTests: XCTestCase {
    func d(_ s: String) -> APIDate { APIDate(s)! }

    func testChargesAuditRequiresAndFormatsDates() throws {
        let e = try Endpoints.chargesAudit(cardID: "card-aurora", from: d("2026-12-01"), to: d("2026-12-31"), currency: "INR")
        XCTAssertEqual(e.path, "/v1/audit/charges")
        XCTAssertEqual(e.query.map { "\($0.name)=\($0.value ?? "")" }, ["from=2026-12-01", "to=2026-12-31", "cardId=card-aurora", "currency=INR"])
        XCTAssertTrue(e.requiresAuthentication)
    }

    func testRequestValidationHappensBeforeAnyNetworkCall() async {
        XCTAssertThrowsError(try Endpoints.chargesAudit(from: d("2026-12-31"), to: d("2026-12-01"))) { XCTAssertEqual($0 as? APIError, .validation([APIError.Issue(path: "to", code: "before_from")])) }
        XCTAssertThrowsError(try Endpoints.chargesAudit(cardID: "bad id&x=1", from: d("2026-12-01"), to: d("2026-12-31")))
        XCTAssertThrowsError(try Endpoints.chargesAudit(from: d("2026-12-01"), to: d("2026-12-31"), currency: "JPY"))
        XCTAssertThrowsError(try Endpoints.costOfCredit(cardID: "../x"))
        XCTAssertThrowsError(try Endpoints.costOfCredit(from: d("2026-12-31"), to: d("2026-01-01")))
    }

    func testCostOfCreditDefaultsToLifetimeMonthly() throws {
        let e = try Endpoints.costOfCredit()
        XCTAssertEqual(e.query.map { "\($0.name)=\($0.value ?? "")" }, ["groupBy=month"])
        let f = try Endpoints.costOfCredit(cardID: "card-1", from: d("2026-10-01"), to: d("2026-12-31"), groupBy: .quarter)
        XCTAssertEqual(f.query.map { "\($0.name)=\($0.value ?? "")" }, ["cardId=card-1", "from=2026-10-01", "to=2026-12-31", "groupBy=quarter"])
    }

    func testHealthIsPublicAndOthersAreNot() {
        XCTAssertFalse(Endpoints.health.requiresAuthentication)
        XCTAssertTrue(Endpoints.me.requiresAuthentication); XCTAssertTrue(Endpoints.overview.requiresAuthentication)
    }

    func testErrorFixturesMapThroughTheClient() async throws {
        let cases: [(String, Int, APIError)] = [
            ("error.unauthenticated.response", 401, .unauthenticated),
            ("error.sync-not-enabled.response", 403, .forbidden(.syncNotEnabled)),
            ("error.not-implemented.response", 501, .notImplemented),
        ]
        for (name, status, expected) in cases {
            let t = MockTransport([.response(status: status, body: try Fixture.data(name), headers: [:])])
            do { _ = try await NetTest.client(t, retry: .none).send(Endpoints.overview); XCTFail(name) }
            catch { XCTAssertEqual(error as? APIError, expected, name) }
        }
    }

    func testFullPipelineFromFixtureThroughClientToDomain() async throws {
        let t = MockTransport([.response(status: 200, body: try Fixture.data("cost-of-credit.response"), headers: [:])])
        let repo = APIInsightsRepository(client: NetTest.client(t))
        let c = try await repo.costOfCredit(cardID: nil, from: nil, to: nil, grouping: .month)
        XCTAssertEqual(c.charges.net, Money(paise: 108_000))
        XCTAssertEqual(t.requests[0].url?.absoluteString, "https://api.example.test/v1/cost-of-credit?groupBy=month")
    }
}
