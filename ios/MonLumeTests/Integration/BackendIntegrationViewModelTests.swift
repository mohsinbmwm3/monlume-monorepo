import XCTest
@testable import MonLume

/// Scripted repository for view-model tests. Counts calls so tests can prove what was (not) requested.
final class FakeInsightsRepository: InsightsRepository {
    var accountResult: Result<AccountStatus, Error>
    var overviewResult: Result<OverviewInsight, Error> = .failure(InsightsError.api(.serverProblemPlaceholder))
    var delayNanos: UInt64 = 0
    private(set) var calls: [String] = []
    private let lock = NSLock()

    init(account: Result<AccountStatus, Error>) { accountResult = account }

    private func record(_ n: String) { lock.lock(); calls.append(n); lock.unlock() }
    private func pause() async throws { if delayNanos > 0 { try await Task.sleep(nanoseconds: delayNanos) } }

    func health() async throws -> Bool { record("health"); try await pause(); return true }
    func account() async throws -> AccountStatus { record("account"); try await pause(); return try accountResult.get() }
    func overview() async throws -> OverviewInsight { record("overview"); try await pause(); return try overviewResult.get() }
    func chargesAudit(cardID: String?, from: APIDate, to: APIDate) async throws -> ChargesAuditInsight {
        record("audit"); try await pause(); return try InsightsMapper.chargesAudit(try Fixture.decode(ChargesAuditDTO.self, "charges-audit.response"))
    }
    func costOfCredit(cardID: String?, from: APIDate?, to: APIDate?, grouping: Reconciliation.Grouping) async throws -> CostOfCreditInsight {
        record("coc"); try await pause(); return try InsightsMapper.costOfCredit(try Fixture.decode(CostOfCreditDTO.self, "cost-of-credit.response"))
    }
}

extension APIError { static var serverProblemPlaceholder: APIError { .server(status: 500, code: nil, requestID: nil) } }

@MainActor
final class BackendIntegrationViewModelTests: XCTestCase {
    func status(user: String, sync: SyncState, caps: [String: Bool]? = nil) -> AccountStatus {
        AccountStatus(userID: user, lifecycle: .active, syncState: sync, consentVersion: sync == .enabled ? 1 : nil, requiredConsentVersion: 1,
                      syncEpoch: 1, wipePending: false,
                      capabilities: caps ?? ["sync": true, "overview": true, "auditCharges": true, "costOfCredit": true, "planPreview": false],
                      supportedSchemaVersions: [1])
    }
    func overview() throws -> OverviewInsight { try InsightsMapper.overview(try Fixture.decode(OverviewDTO.self, "overview.response")) }
    func model(_ repo: FakeInsightsRepository) -> BackendIntegrationViewModel {
        BackendIntegrationViewModel(repository: repo, from: APIDate("2026-12-01")!, to: APIDate("2026-12-31")!)
    }
    /// Waits until the model stops loading.
    func settle(_ vm: BackendIntegrationViewModel) async {
        for _ in 0..<200 where vm.isLoading { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testSyncEnabledAccountLoadsEverything() async throws {
        let repo = FakeInsightsRepository(account: .success(status(user: "alice", sync: .enabled)))
        repo.overviewResult = .success(try overview())
        let vm = model(repo)
        vm.refresh(); await settle(vm)
        XCTAssertEqual(vm.health.value, true); XCTAssertEqual(vm.account.value?.userID, "alice")
        XCTAssertEqual(vm.overview.value?.netWorth.netWorth, Money(paise: -10_700_000))
        XCTAssertEqual(vm.chargesAudit.value?.netCharges, Money(paise: 108_000))
        XCTAssertEqual(vm.costOfCredit.value?.charges.net, Money(paise: 108_000))
        XCTAssertEqual(vm.displayedAccountID, "alice")
    }

    func testAccountWithoutSyncNeverRequestsSyncDependentData() async {
        let repo = FakeInsightsRepository(account: .success(status(user: "bob", sync: .notEnrolled)))
        let vm = model(repo)
        vm.refresh(); await settle(vm)
        XCTAssertEqual(repo.calls, ["health", "account"])                    // overview, audit and cost of credit were not requested
        XCTAssertEqual(vm.overview, .failed(.syncNotEnabled)); XCTAssertEqual(vm.chargesAudit, .failed(.syncNotEnabled)); XCTAssertEqual(vm.costOfCredit, .failed(.syncNotEnabled))
        XCTAssertEqual(vm.account.value?.userID, "bob")
    }

    func testUnsupportedCapabilityIsShownAsUnsupportedWithoutACall() async {
        let caps = ["sync": true, "overview": true, "auditCharges": false, "costOfCredit": false]
        let repo = FakeInsightsRepository(account: .success(status(user: "alice", sync: .enabled, caps: caps)))
        repo.overviewResult = .success(try! overview())
        let vm = model(repo)
        vm.refresh(); await settle(vm)
        XCTAssertEqual(vm.chargesAudit, .failed(.unsupported("Charges audit"))); XCTAssertEqual(vm.costOfCredit, .failed(.unsupported("Cost of credit")))
        XCTAssertFalse(repo.calls.contains("audit")); XCTAssertFalse(repo.calls.contains("coc"))
    }

    func testOfflineFailsGracefullyEverywhere() async {
        let repo = FakeInsightsRepository(account: .failure(InsightsError.api(.offline)))
        let vm = model(repo)
        vm.refresh(); await settle(vm)
        XCTAssertEqual(vm.account, .failed(.offline)); XCTAssertEqual(vm.overview, .failed(.offline)); XCTAssertEqual(vm.costOfCredit, .failed(.offline))
        XCTAssertNil(vm.displayedAccountID)
    }

    func testUnauthenticatedAndServerErrorsMapToPlainStates() async {
        let cases: [(InsightsError, IntegrationFailure)] = [
            (.api(.unauthenticated), .notSignedIn),
            (.api(.server(status: 500, code: nil, requestID: nil)), .serverProblem),
            (.api(.timedOut), .timedOut),
            (.mapping(.inconsistentTotals("x")), .unreadableResponse)]
        for (error, expected) in cases {
            let vm = model(FakeInsightsRepository(account: .failure(error)))
            vm.refresh(); await settle(vm)
            XCTAssertEqual(vm.account, .failed(expected))
            XCTAssertFalse(expected.message.isEmpty)
        }
    }

    func testCancelStopsLoadingAndPublishesNothing() async {
        let repo = FakeInsightsRepository(account: .success(status(user: "alice", sync: .enabled)))
        repo.delayNanos = 200_000_000
        let vm = model(repo)
        vm.refresh(); XCTAssertTrue(vm.isLoading); XCTAssertEqual(vm.account, .loading)
        vm.cancel()
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(vm.isLoading); XCTAssertEqual(vm.account, .idle); XCTAssertEqual(vm.health, .idle); XCTAssertNil(vm.displayedAccountID)
    }

    func testNewerRefreshWinsOverStaleResults() async {
        let repo = FakeInsightsRepository(account: .success(status(user: "alice", sync: .notEnrolled)))
        repo.delayNanos = 100_000_000
        let vm = model(repo)
        vm.refresh()
        try? await Task.sleep(nanoseconds: 30_000_000)
        repo.accountResult = .success(status(user: "bob", sync: .notEnrolled))
        vm.refresh(); await settle(vm)
        XCTAssertEqual(vm.account.value?.userID, "bob"); XCTAssertEqual(vm.displayedAccountID, "bob")
    }

    func testResetOnIdentityChangeDropsEverythingFromThePreviousAccount() async throws {
        let repo = FakeInsightsRepository(account: .success(status(user: "alice", sync: .enabled)))
        repo.overviewResult = .success(try overview())
        let vm = model(repo)
        vm.refresh(); await settle(vm)
        XCTAssertNotNil(vm.overview.value)
        vm.reset()
        XCTAssertEqual(vm.overview, .idle); XCTAssertEqual(vm.account, .idle); XCTAssertEqual(vm.costOfCredit, .idle); XCTAssertNil(vm.displayedAccountID)
        // Bob signs in next: none of alice's numbers appear.
        repo.accountResult = .success(status(user: "bob", sync: .notEnrolled))
        vm.refresh(); await settle(vm)
        XCTAssertNil(vm.overview.value); XCTAssertNil(vm.costOfCredit.value); XCTAssertEqual(vm.displayedAccountID, "bob")
    }

    func testFetchedDataNeverTouchesTheLocalStore() async throws {
        let local = AppStore(repo: MemoryRepository())
        local.startDemo()
        let before = local.data.cash
        let repo = FakeInsightsRepository(account: .success(status(user: "alice", sync: .enabled)))
        repo.overviewResult = .success(try overview())
        let vm = model(repo)
        vm.refresh(); await settle(vm)
        XCTAssertEqual(local.data.cash, before)                              // the view model has no path to the store
        XCTAssertTrue(local.isDemo)
    }
}
