import XCTest
import LocalAuthentication
@testable import MonLume

/// First-time setup and what the next launch finds.
@MainActor
final class VaultSetupTests: XCTestCase {
    final class Plain: FinanceRepository {
        var state: PersistedState?
        init(cash: Money) { var d = FinanceData.empty; d.cash = cash; state = PersistedState(hasOnboarded: true, isDemo: false, data: d, prefs: Preferences()) }
        func load() -> LoadOutcome { state.map { .loaded($0) } ?? .empty }
        func save(_ s: PersistedState) throws { state = s }
        func setAsideUnreadable() throws -> String { "" }
        func wipe() throws { state = nil }
    }
    final class SwitchableAuth: DeviceAuthenticating {
        var fake = FakeDeviceAuthentication(result: .failure(.cancelled))
        var isDevicePasscodeSet: Bool { true }
        func authenticate(reason: String) async throws -> LAContext { try await fake.authenticate(reason: reason) }
    }
    let keychain = InMemoryKeychain()
    lazy var files = TestSupport.tempStore(self)
    lazy var markers = TestSupport.tempStore(self)
    let plain = Plain(cash: .rupees(77))

    func launch(_ auth: DeviceAuthenticating = FakeDeviceAuthentication()) -> (AppStore, SessionCoordinator) {
        let vaultFiles = files, active = PlaintextMigrator.activeStore(in: markers) == "vault"
        let store = AppStore(repo: active ? LockedRepository() : plain)
        return (store, SessionCoordinator(store: store, vault: VaultSession(vaultID: "v", keys: VaultKeyManager(keychain: keychain), auth: auth), plain: plain, markerStore: markers) { ring in
            EncryptedFinanceRepository(store: EncryptedRecordStore(files: vaultFiles, vaultID: "v", keyring: ring), keyring: ring)
        })
    }

    func testSetupThenRelaunchUnlocksTheSameData() async {
        let (store, session) = launch()
        await session.setUpVault(acknowledgedRecoveryRisk: true)
        XCTAssertEqual(session.phase, .unlocked); XCTAssertTrue(store.encryptsAtRest); XCTAssertEqual(store.data.cash, .rupees(77))
        store.updateCash(.rupees(88))
        let (again, second) = launch()
        await second.start(); XCTAssertEqual(second.phase, .locked)
        await second.unlock(); XCTAssertEqual(again.data.cash, .rupees(88))
    }

    /// Deleting the app removes its files but not its Keychain items.
    func testSetupAfterReinstallingReusesTheLeftoverKeyAndMarksTheVaultActive() async throws {
        await launch().1.setUpVault(acknowledgedRecoveryRisk: true)
        for n in try files.list() { try files.remove(n) }; for n in try markers.list() { try markers.remove(n) }
        let (store, session) = launch()
        await session.setUpVault(acknowledgedRecoveryRisk: true)
        XCTAssertEqual(session.phase, .unlocked); XCTAssertTrue(session.usesVault); XCTAssertTrue(store.encryptsAtRest); XCTAssertEqual(store.data.cash, .rupees(77))
        store.updateCash(.rupees(99))
        let (again, second) = launch()
        await second.start(); await second.unlock()
        XCTAssertEqual(again.data.cash, .rupees(99))
    }

    func testAVaultThatWasNeverMarkedActiveIsKeptNotOverwritten() async throws {
        let (store, session) = launch()
        await session.setUpVault(acknowledgedRecoveryRisk: true); store.updateCash(.rupees(123))
        try markers.remove(PlaintextMigrator.markerName)
        let (again, second) = launch()
        await second.setUpVault(acknowledgedRecoveryRisk: true)
        XCTAssertEqual(second.phase, .unlocked); XCTAssertEqual(again.data.cash, .rupees(123))
    }

    func testCancelledOrImpossibleSetupStaysOnTheSetupScreen() async {
        for auth in [FakeDeviceAuthentication(result: .failure(.cancelled)), FakeDeviceAuthentication(result: .failure(.lockedOut)), FakeDeviceAuthentication(passcodeSet: false)] {
            let (store, session) = launch(auth)
            await session.setUpVault(acknowledgedRecoveryRisk: true)
            XCTAssertEqual(session.phase, .needsSetup); XCTAssertNotNil(session.lastMessage)
            await session.scenePhaseChanged(.active)
            XCTAssertEqual(session.phase, .needsSetup); XCTAssertFalse(session.usesVault); XCTAssertEqual(store.data.cash, .rupees(77))
        }
    }

    func testRelaunchPromptsOnceWhicheverComesFirst() async {
        await launch().1.setUpVault(acknowledgedRecoveryRisk: true)
        let (_, sceneFirst) = launch()
        await sceneFirst.scenePhaseChanged(.active); await sceneFirst.start(); XCTAssertEqual(sceneFirst.phase, .unlocked)
        let (_, startFirst) = launch()
        await startFirst.start(); XCTAssertEqual(startFirst.phase, .locked)
        await startFirst.scenePhaseChanged(.active); XCTAssertEqual(startFirst.phase, .unlocked)
    }

    func testCancellingThePromptDoesNotPromptAgainUntilTheNextReturn() async {
        await launch().1.setUpVault(acknowledgedRecoveryRisk: true)
        let auth = SwitchableAuth()
        let (_, session) = launch(auth)
        await session.start(); await session.scenePhaseChanged(.active); XCTAssertEqual(session.phase, .locked)
        auth.fake.result = .success(())
        await session.scenePhaseChanged(.inactive); await session.scenePhaseChanged(.active)   // the prompt closing
        XCTAssertEqual(session.phase, .locked)
        await session.scenePhaseChanged(.background); await session.scenePhaseChanged(.active)
        XCTAssertEqual(session.phase, .unlocked)
    }
}
