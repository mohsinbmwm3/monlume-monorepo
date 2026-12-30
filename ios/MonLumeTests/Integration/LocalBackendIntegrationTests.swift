#if DEBUG
import XCTest
@testable import MonLume

/// Runs against the real local mock backend (`cd backend && npm run local`, http://127.0.0.1:8787) with its synthetic
/// identities: alice (sync enabled), bob (sync not enabled), and no identity. Skipped, not failed, when the server isn't
/// running, so the unit-test suite stays hermetic. Debug builds only.
@MainActor
final class LocalBackendIntegrationTests: XCTestCase {
    func make(_ identity: LocalIdentityAuthentication.Identity?) throws -> (client: DefaultAPIClient, repo: APIInsightsRepository) {
        let config = try APIEnvironments.configuration(for: .local)
        let client = DefaultAPIClient(configuration: config, transport: URLSessionTransport(requestTimeout: 3),
                                      authentication: LocalIdentityAuthentication(identity: identity), retry: .none)
        return (client, APIInsightsRepository(client: client))
    }

    override func setUp() async throws {
        let (_, repo) = try make(nil)
        do { _ = try await repo.health() }
        catch { throw XCTSkip("Local backend isn't running at \(APIConfiguration.localMockURL.absoluteString). Start it with: cd backend && npm run local") }
    }

    let from = APIDate("2026-12-01")!, to = APIDate("2026-12-31")!

    func testHealthIsPublic() async throws {
        let ok = try await make(nil).repo.health()
        XCTAssertTrue(ok)
    }

    func testAliceIsSyncEnabled() async throws {
        let me = try await make(.alice).repo.account()
        XCTAssertEqual(me.syncState, .enabled); XCTAssertEqual(me.lifecycle, .active)
        XCTAssertTrue(me.supports(.overview)); XCTAssertTrue(me.supports(.costOfCredit)); XCTAssertFalse(me.supports(.planPreview))
        XCTAssertEqual(me.supportedSchemaVersions, [1])
    }

    func testBobHasAnAccountButNoSync() async throws {
        let me = try await make(.bob).repo.account()
        XCTAssertEqual(me.syncState, .notEnrolled); XCTAssertFalse(me.syncEnabled)
    }

    func testMissingIdentityIsRejectedWith401() async throws {
        do { _ = try await make(nil).repo.account(); XCTFail("should be unauthenticated") }
        catch { XCTAssertEqual(error as? InsightsError, .api(.unauthenticated)) }
    }

    func testBobIsForbiddenFromSyncDependentEndpoints() async throws {
        let repo = try make(.bob).repo
        do { _ = try await repo.overview(); XCTFail() } catch { XCTAssertEqual(error as? InsightsError, .syncNotEnabled) }
        do { _ = try await repo.chargesAudit(cardID: nil, from: from, to: to); XCTFail() } catch { XCTAssertEqual(error as? InsightsError, .syncNotEnabled) }
        do { _ = try await repo.costOfCredit(cardID: nil, from: nil, to: nil, grouping: .month); XCTFail() } catch { XCTAssertEqual(error as? InsightsError, .syncNotEnabled) }
    }

    func testBobForbiddenIsTheTypedHTTP403() async throws {
        let client = try make(.bob).client
        do { _ = try await client.send(Endpoints.overview); XCTFail() } catch { XCTAssertEqual(error as? APIError, .forbidden(.syncNotEnabled)) }
    }

    func testAliceOverviewDecodesMapsAndKeepsPartialIndicators() async throws {
        let o = try await make(.alice).repo.overview()
        XCTAssertEqual(o.currency, "INR")
        XCTAssertEqual(o.netWorth.assets - o.netWorth.liabilities, o.netWorth.netWorth)      // the mapper already enforces this; assert it holds end to end
        for c in o.cards.items where c.exposure == nil { XCTAssertFalse(c.isComplete); XCTAssertFalse(c.missingComponents.isEmpty) }   // unknown is never zero
        if o.cards.items.contains(where: { $0.exposure == nil }) { XCTAssertFalse(o.cards.isComplete); XCTAssertFalse(o.isComplete) }
    }

    func testAliceChargesAuditAndCostOfCreditAgree() async throws {
        let repo = try make(.alice).repo
        let audit = try await repo.chargesAudit(cardID: nil, from: from, to: to)
        let coc = try await repo.costOfCredit(cardID: nil, from: from, to: to, grouping: .month)
        XCTAssertEqual(audit.charges.net, audit.charges.interest + audit.charges.fees + audit.charges.taxes - audit.charges.reversals)
        XCTAssertEqual(coc.charges.net, coc.charges.interest + coc.charges.fees + coc.charges.taxes - coc.charges.reversals)
        XCTAssertEqual(coc.currency, "INR")
        XCTAssertEqual(coc.byCard.reduce(Money.zero) { $0 + $1.net }, coc.charges.net)
    }

    func testServerSideValidationIsTyped() async throws {
        let client = try make(.alice).client
        let noDates = Endpoint<ChargesAuditDTO>(method: .get, path: "/v1/audit/charges")
        do { _ = try await client.send(noDates); XCTFail() }
        catch {
            guard case APIError.validation(let issues)? = error as? APIError else { return XCTFail("\(error)") }
            XCTAssertEqual(Set(issues.map(\.path)), ["from", "to"])
        }
        let badGroup = Endpoint<CostOfCreditDTO>(method: .get, path: "/v1/cost-of-credit", query: [URLQueryItem(name: "groupBy", value: "week")])
        do { _ = try await client.send(badGroup); XCTFail() }
        catch {
            guard case APIError.validation(let issues)? = error as? APIError else { return XCTFail("\(error)") }
            XCTAssertEqual(issues.map(\.path), ["groupBy"])
        }
    }

    func testRequestCancellation() async throws {
        let client = try make(.alice).client
        let task = Task { try await client.send(Endpoints.me) }
        task.cancel()
        do { _ = try await task.value; XCTFail("a cancelled task must not succeed") }
        catch { XCTAssertEqual(error as? APIError, .cancelled) }
    }

    func testAccountsAreIsolated() async throws {
        let aliceMe = try await make(.alice).repo.account(), bobMe = try await make(.bob).repo.account()
        XCTAssertNotEqual(aliceMe.userID, bobMe.userID)
        // Bob can't read anything derived from Alice's records, even by asking for Alice's card id.
        do { _ = try await make(.bob).repo.costOfCredit(cardID: "card-aurora", from: nil, to: nil, grouping: .month); XCTFail() }
        catch { XCTAssertEqual(error as? InsightsError, .syncNotEnabled) }
    }

    func testViewModelEndToEndForBothIdentities() async throws {
        let env = try DebugIntegrationEnvironment(initial: .alice)
        let vm = env.viewModel
        vm.refresh()
        for _ in 0..<300 where vm.isLoading { try await Task.sleep(nanoseconds: 10_000_000) }
        let aliceID = vm.displayedAccountID
        XCTAssertNotNil(aliceID); XCTAssertNotNil(vm.overview.value); XCTAssertNotNil(vm.costOfCredit.value)

        env.switchIdentity(.bob)
        XCTAssertEqual(vm.overview, .idle)                                   // nothing from alice survives the switch
        vm.refresh()
        for _ in 0..<300 where vm.isLoading { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotEqual(aliceID, vm.displayedAccountID)
        XCTAssertEqual(vm.overview, .failed(.syncNotEnabled)); XCTAssertNil(vm.costOfCredit.value)
    }
}

final class LocalIdentityAuthenticationTests: XCTestCase {
    func testHeaderIsSetOnlyWhenAnIdentityIsChosen() async throws {
        let url = URL(string: "http://127.0.0.1:8787/v1/me")!
        let withID = try await LocalIdentityAuthentication(identity: .bob).authenticate(URLRequest(url: url))
        XCTAssertEqual(withID.value(forHTTPHeaderField: "x-local-identity"), "bob")
        let none = try await LocalIdentityAuthentication(identity: nil).authenticate(URLRequest(url: url))
        XCTAssertNil(none.value(forHTTPHeaderField: "x-local-identity"))
    }
}
#endif
