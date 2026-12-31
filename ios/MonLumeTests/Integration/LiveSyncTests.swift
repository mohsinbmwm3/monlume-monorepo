#if DEBUG
import XCTest
@testable import MonLume

/// The app's real sync stack (encrypted vault on disk, outbox, URLSession) against a real running backend, with fictional data.
///
/// - `MONLUME_E2E_URL` (default http://127.0.0.1:8788): a backend started with `MONLUME_LOCAL_TEST_CONTROLS=1`, where each test uses its
///   own throwaway account. Start it with `scripts/ios-e2e.sh`.
/// - The ordinary local backend on 8787, as alice: one journey that cleans up after itself.
/// Skipped, not failed, when the server isn't running.
@MainActor
final class LiveSyncTests: XCTestCase {
    /// Passes requests through, except where a test cuts the connection.
    final class Line: HTTPTransport {
        let real: HTTPTransport = URLSessionTransport(requestTimeout: 5)
        var down = false
        var loseAnswerTo: String?                       // the request reaches the server; its answer doesn't come back
        var sent: [(what: String, body: Data?)] = []
        func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if down { throw URLError(.notConnectedToInternet) }
            let what = "\(r.httpMethod ?? "GET") \(r.url!.path)"
            let answer = try await real.send(r)
            sent.append((what, r.httpBody))
            if loseAnswerTo == what { loseAnswerTo = nil; throw URLError(.networkConnectionLost) }
            return answer
        }
    }

    static var controlled: URL { ProcessInfo.processInfo.environment["MONLUME_E2E_URL"].flatMap(URL.init(string:)) ?? URL(string: "http://127.0.0.1:8788")! }

    func client(_ line: HTTPTransport, _ auth: LocalIdentityAuthentication, base: URL) throws -> DefaultAPIClient {
        DefaultAPIClient(configuration: try APIConfiguration.make(kind: .local, baseURL: base), transport: line, authentication: auth, retry: .none)
    }
    func requireServer(_ base: URL) async throws {
        do { _ = try await client(Line(), LocalIdentityAuthentication(identity: nil), base: base).send(Endpoints.health) }
        catch { throw XCTSkip("No backend at \(base.absoluteString)") }
    }
    func newUser() -> String { "e2e-\(UUID().uuidString.lowercased().prefix(18))" }
    func device(_ user: String) throws -> (TestDevice, Line) {
        let line = Line()
        return (try TestDevice(self, client: client(line, LocalIdentityAuthentication(syntheticUser: user), base: Self.controlled)), line)
    }
    func purge() async throws {
        var r = URLRequest(url: Self.controlled.appendingPathComponent("__local/purge")); r.httpMethod = "POST"
        let (_, resp) = try await URLSession.shared.data(for: r)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200, "backend needs MONLUME_LOCAL_TEST_CONTROLS=1")
    }
    /// Fictional records of every kind the app models. "Demo" provenance is replaced because the server refuses it.
    func fillWithFictionalData(_ s: AppStore) throws {
        let json = try String(decoding: JSONEncoder().encode(DemoSeed.make()), as: UTF8.self).replacingOccurrences(of: #""demo""#, with: #""manual""#)
        s.data = try JSONDecoder().decode(FinanceData.self, from: Data(json.utf8))
        s.save()
    }
    func assertSameMoney(_ a: AppStore, _ b: AppStore, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.netWorth, b.netWorth, file: file, line: line); XCTAssertEqual(a.exposure, b.exposure, file: file, line: line)
        XCTAssertEqual(a.portfolio.value, b.portfolio.value, file: file, line: line); XCTAssertEqual(a.portfolio.cost, b.portfolio.cost, file: file, line: line)
        XCTAssertEqual(a.costOfCredit(), b.costOfCredit(), file: file, line: line)
    }

    /// The milestone's journey, against the ordinary backend.
    func testARecordTravelsFromOneDeviceToAnotherOnTheRunningBackend() async throws {
        let base = APIConfiguration.localMockURL
        try await requireServer(base)
        let lineA = Line(), lineB = Line()
        let a = try TestDevice(self, client: client(lineA, LocalIdentityAuthentication(identity: .alice), base: base))
        let b = try TestDevice(self, client: client(lineB, LocalIdentityAuthentication(identity: .alice), base: base))
        try await a.turnOn(); XCTAssertEqual(a.sync.phase, .idle, a.store.sync?.lastError ?? "")
        let before = a.store.exposure

        // Created offline: encrypted on disk and waiting in the outbox.
        lineA.down = true
        let name = "Fictional card \(UUID().uuidString.prefix(8))"
        a.store.addCard(name: name, limit: .rupees(50_000), billed: Money(paise: 1_234_56))
        let id = try XCTUnwrap(a.store.data.cards.last?.id)
        XCTAssertEqual(Set(a.outbox.map(\.key)), ["creditCard/\(id)", "cardSnapshot/snap-\(id)"])
        let files = try TestSupport.allBytes(a.files)
        XCTAssertFalse(files.isEmpty); // The vault's file headers carry a record's random id by design; its content, and the outbox, must not be readable.
        for f in files { for secret in [name, "12345600", "123456", "cardSnapshot", a.outbox[0].id] { XCTAssertNil(f.range(of: Data(secret.utf8)), secret) } }
        a.relaunch()
        XCTAssertEqual(a.outbox.count, 2); XCTAssertEqual(a.store.data.cards.last?.name, name)

        lineA.down = false; await a.run()
        XCTAssertEqual(a.sync.phase, .idle); XCTAssertTrue(a.outbox.isEmpty); XCTAssertEqual(lineA.sent.filter { $0.what == "POST /v1/sync/push" }.count, 1)

        try await b.turnOn()
        let got = try XCTUnwrap(b.store.data.cards.first { $0.id == id })
        XCTAssertEqual(got.name, name); XCTAssertEqual(got.remainingBilled, Money(paise: 1_234_56)); XCTAssertEqual(got.limit, .rupees(50_000))
        assertSameMoney(a.store, b.store); XCTAssertEqual(b.store.exposure, before + Money(paise: 1_234_56))

        // Clean up from the second device; the first one follows.
        b.store.data.cards.removeAll { $0.id == id }; b.store.save(); await b.run(); await a.run()
        XCTAssertNil(a.store.card(id)); XCTAssertEqual(a.store.exposure, before); XCTAssertEqual(b.store.exposure, before)
    }

    func testAFullDataSetSyncsAndTotalsAgreeWithTheServer() async throws {
        try await requireServer(Self.controlled)
        let user = newUser(), (a, line) = try device(user), (b, _) = try device(user)
        try fillWithFictionalData(a.store)
        try await a.turnOn()
        XCTAssertEqual(a.sync.phase, .idle, a.store.sync?.lastError ?? ""); XCTAssertEqual(a.store.sync?.rejected.map { "\($0.key) \($0.rejectedCode ?? "")" }, []); XCTAssertEqual(a.store.sync?.unsyncable, [])
        try await b.turnOn()
        XCTAssertEqual(b.store.data.cards.count, a.store.data.cards.count); XCTAssertEqual(b.store.data.statements.count, a.store.data.statements.count)
        XCTAssertEqual(b.store.data.entries.count, a.store.data.entries.count); XCTAssertEqual(b.store.data.emiPlans.count, a.store.data.emiPlans.count)
        XCTAssertEqual(b.store.data.goals.count, a.store.data.goals.count); XCTAssertEqual(b.store.data.snapshots.count, a.store.data.snapshots.count)
        XCTAssertEqual(b.store.data.plan, a.store.data.plan); XCTAssertEqual(b.store.data.cash, a.store.data.cash)
        assertSameMoney(a.store, b.store)
        // The server's own arithmetic agrees with the app's.
        let overview = try await APIInsightsRepository(client: a.client).overview()
        XCTAssertEqual(overview.netWorth.assets, a.store.data.cash + a.store.portfolio.value)

        let writes = line.sent.filter { $0.what == "POST /v1/sync/push" }.count
        await b.run(); await a.run()
        XCTAssertEqual(line.sent.filter { $0.what == "POST /v1/sync/push" }.count, writes)       // nothing echoes

        // Reconciliation: both sides ran the same checks on the same statements.
        for d in [a, b] {
            let rows = try await d.sync.reconcileWithCloud()
            XCTAssertEqual(rows.count, d.store.data.statements.count); XCTAssertEqual(rows.filter { $0.outcome != .agrees }, [])
        }
        let card = try XCTUnwrap(a.store.data.statements.first?.cardID)
        let one = try await a.sync.reconcileWithCloud(cardID: card)
        XCTAssertTrue(one.allSatisfy { $0.cardID == card && $0.outcome == .agrees })

        // Export: everything, once, readable.
        let export = try await b.sync.exportCloudData()
        XCTAssertEqual(export.records.count, export.manifest.recordCount); XCTAssertEqual(Set(export.records.map { RecordMapper.key($0.kind, $0.recordId) }), Set(a.store.sync!.mirror.keys))
        let url = try ExportFile.write(export.json(), prefix: "e2e"); defer { ExportFile.discard(url) }
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(contentsOf: url)))
    }

    /// Imported statements on the real backend: accepted, identical on a second device, corrected by a newer statement, and gone everywhere after undo.
    func testImportedStatementsSyncAndUndoEverywhere() async throws {
        try await requireServer(Self.controlled)
        let user = newUser(), (a, line) = try device(user), (b, _) = try device(user)
        try await a.turnOn(); try await b.turnOn()
        let importer = StatementImporter(store: a.store)
        func add(_ text: String) async { await importer.load(.success(StatementFixtures.pdf(text))); XCTAssertTrue(importer.canSave); importer.save(); importer.discard() }
        await add(StatementFixtures.icici)
        importer.isPresented = false; await add(StatementFixtures.bank)
        let card = try XCTUnwrap(a.store.data.cards.first), account = try XCTUnwrap(a.store.data.bankAccounts.first)
        XCTAssertTrue(a.store.recordPayment(.rupees(618), cardID: card.id, from: account.id, date: StatementDate.whole("20/12/2026")!))
        await a.run(); XCTAssertEqual(a.sync.phase, .idle, a.store.sync?.lastError ?? ""); XCTAssertTrue(a.outbox.isEmpty)
        XCTAssertEqual(a.store.sync?.rejected.map { "\($0.key) \($0.rejectedCode ?? "")" }, []); XCTAssertEqual(a.store.sync?.unsyncable, [])
        for m in line.sent { XCTAssertNil(m.body?.range(of: Data("ATM CASH".utf8))) }          // bank transactions never leave the device

        await b.run()
        assertSameMoney(a.store, b.store); XCTAssertEqual(b.store.data.totalCash, .rupees(114_382)); XCTAssertEqual(b.store.data.cards.first?.remainingBilled, .rupees(8_000))
        XCTAssertEqual(b.store.data.statements.count, 1); XCTAssertEqual(b.store.origin(card: b.store.data.cards[0]).kind, .synced)
        let rows = try await b.sync.reconcileWithCloud(); XCTAssertEqual(rows.filter { $0.outcome != .agrees }, [])
        let overview = try await APIInsightsRepository(client: a.client).overview(); XCTAssertEqual(overview.netWorth.assets, a.store.data.totalCash)
        a.relaunch(); XCTAssertEqual(a.store.data.bankTransactions.count, 3); XCTAssertEqual(a.store.data.imports.count, 2)

        for i in a.store.data.imports { try a.store.undoImport(i.id) }
        await a.run(); await b.run()
        XCTAssertEqual(a.store.sync?.rejected.count, 0); XCTAssertTrue(b.store.data.statements.isEmpty); XCTAssertTrue(b.store.data.bankAccounts.isEmpty); XCTAssertTrue(b.store.data.balances.isEmpty)
        assertSameMoney(a.store, b.store)
    }

    func testALostAnswerAndACrashDoNotDuplicateAnything() async throws {
        try await requireServer(Self.controlled)
        let user = newUser(), (a, line) = try device(user), (b, _) = try device(user)
        try await a.turnOn()
        a.store.updateCash(.rupees(1000)); a.store.addCard(name: "Card", limit: nil, billed: .rupees(500))
        line.loseAnswerTo = "POST /v1/sync/push"
        await a.run()
        XCTAssertEqual(a.outbox.filter(\.sentOnce).count, 4)
        let ids = Set(a.outbox.map(\.id))
        a.relaunch(); XCTAssertEqual(Set(a.outbox.map(\.id)), ids)
        a.store.recordPayment(.rupees(100), cardID: a.store.data.cards[0].id)
        await a.run()
        XCTAssertTrue(a.outbox.isEmpty); XCTAssertEqual(a.store.sync?.conflicts.count, 0); XCTAssertEqual(a.sync.phase, .idle)
        try await b.turnOn()
        XCTAssertEqual(b.store.data.cards.count, 1); XCTAssertEqual(b.store.data.cards[0].remainingBilled, .rupees(400)); XCTAssertEqual(b.store.data.cash, .rupees(900)); assertSameMoney(a.store, b.store)
    }

    func testConflictsAndDeletionsAcrossDevices() async throws {
        try await requireServer(Self.controlled)
        let user = newUser(), (a, _) = try device(user), (b, _) = try device(user)
        a.store.updateGoal(Goal(id: "g", title: "Base", target: .rupees(1), allocated: .zero, targetDate: nil))
        a.store.addCard(name: "Card", limit: nil, billed: .rupees(5))
        try await a.turnOn(); try await b.turnOn()
        a.store.updateGoal(Goal(id: "g", title: "From A", target: .rupees(2), allocated: .zero, targetDate: nil)); await a.run()
        b.store.updateGoal(Goal(id: "g", title: "From B", target: .rupees(3), allocated: .zero, targetDate: nil)); await b.run()
        XCTAssertEqual(b.sync.phase, .blocked(.conflicts(1)))
        b.sync.resolve(try XCTUnwrap(b.store.sync?.conflicts.first?.id), .keepMine); await b.run(); await a.run()
        XCTAssertEqual(a.store.data.goals.map(\.title), ["From B"]); XCTAssertEqual(b.sync.phase, .idle)

        let card = a.store.data.cards[0].id
        a.store.data.cards = []; a.store.save(); await a.run()
        var c = b.store.data.cards[0]; c.name = "Renamed"; b.store.updateCard(c); await b.run()
        while let x = b.store.sync?.conflicts.first { b.sync.resolve(x.id, .keepMine) }
        await b.run(); await a.run()
        XCTAssertEqual(b.sync.phase, .idle, b.store.sync?.lastError ?? ""); XCTAssertEqual(b.store.sync?.rejected.count, 0)
        XCTAssertEqual(a.store.data.cards.map(\.name), ["Renamed"]); XCTAssertNotEqual(a.store.data.cards[0].id, card); assertSameMoney(a.store, b.store)
    }

    func testWipeWithdrawalAndRecoveryOnTheRealBackend() async throws {
        try await requireServer(Self.controlled)
        let user = newUser(), (a, line) = try device(user), (b, _) = try device(user)
        try fillWithFictionalData(a.store); try await a.turnOn(); try await b.turnOn()
        let worth = a.store.netWorth

        // Withdraw and return: unchanged records don't come back as conflicts.
        try await a.sync.withdrawConsent(); XCTAssertEqual(a.sync.phase, .off)
        await assertThrows(APIError.forbidden(.syncNotEnabled)) { _ = try await a.client.send(Endpoints.pull(cursor: nil)) }
        try await a.turnOn()
        XCTAssertEqual(a.store.sync?.conflicts.map(\.key), []); XCTAssertEqual(a.store.sync?.rejected.map(\.key), []); XCTAssertEqual(a.sync.phase, .idle)

        // Wipe, with the answer lost: the server did it, and the app finds out on the next try.
        line.loseAnswerTo = "DELETE /v1/sync/data"
        do { try await a.sync.wipeCloud(); XCTFail() } catch {}
        await a.run(); XCTAssertEqual(a.sync.phase, .blocked(.wipePending)); XCTAssertEqual(a.store.netWorth, worth)
        await assertThrows(APIError.wipeInProgress) { try await a.sync.enableSync(acknowledgingServerReadable: true) }
        try await purge()
        await a.run(); await b.run()
        XCTAssertEqual(a.sync.phase, .off); XCTAssertEqual(b.sync.phase, .off); XCTAssertEqual(b.store.netWorth, worth)
        try await b.sync.enableSync(acknowledgingServerReadable: true)
        let empty = try await b.client.send(Endpoints.snapshot(cursor: nil)); XCTAssertEqual(empty.records.count, 0)
        b.sync.approveInitialUpload(true); await b.run()
        XCTAssertEqual(b.sync.phase, .idle, b.store.sync?.lastError ?? ""); XCTAssertEqual(b.store.netWorth, worth)
        try await a.turnOn(); XCTAssertEqual(a.store.sync?.conflicts.map(\.key), []); assertSameMoney(a.store, b.store)
    }

    func testAccountsAreIsolatedAndSwitchingIsExplicit() async throws {
        try await requireServer(Self.controlled)
        let first = newUser(), second = newUser(), (a, _) = try device(first)
        a.store.updateGoal(Goal(id: "g", title: "First account", target: .rupees(1), allocated: .zero, targetDate: nil)); try await a.turnOn()

        // The same installation, now signed in as somebody else.
        let line = Line()
        let other = SyncService(store: a.store, client: try client(line, LocalIdentityAuthentication(syntheticUser: second), base: Self.controlled))
        a.store.updateGoal(Goal(id: "g2", title: "Written after", target: .rupees(1), allocated: .zero, targetDate: nil))
        other.syncNow(); await other.waitUntilIdle()
        XCTAssertEqual(other.phase, .blocked(.accountMismatch)); XCTAssertEqual(Set(line.sent.map(\.what)), ["GET /v1/me"])
        try await other.unlinkAccount()
        try await other.enableSync(acknowledgingServerReadable: true); other.approveInitialUpload(false); other.syncNow(); await other.waitUntilIdle()
        XCTAssertEqual(other.phase, .idle); XCTAssertEqual(line.sent.filter { $0.what == "POST /v1/sync/push" }.count, 0)
        let theirs = try await client(Line(), LocalIdentityAuthentication(syntheticUser: second), base: Self.controlled).send(Endpoints.snapshot(cursor: nil))
        let ours = try await a.client.send(Endpoints.snapshot(cursor: nil))
        XCTAssertEqual(theirs.records.count, 0); XCTAssertEqual(ours.records.map(\.recordId), ["g"])
    }

    func testSensitiveRequestsNeedARecentSignInAndTheRightScope() async throws {
        try await requireServer(Self.controlled)
        let user = newUser(), (a, _) = try device(user)
        a.store.updateGoal(Goal(id: "g", title: "Kept", target: .rupees(1), allocated: .zero, targetDate: nil)); try await a.turnOn()
        let stale = LocalIdentityAuthentication(syntheticUser: user); stale.signInAge = 3600
        let old = SyncService(store: a.store, client: try client(Line(), stale, base: Self.controlled))
        await assertThrows(APIError.forbidden(.reauthRequired)) { try await old.wipeCloud() }
        await assertThrows(APIError.forbidden(.reauthRequired)) { try await old.deleteAccount() }
        await assertThrows(APIError.forbidden(.reauthRequired)) { _ = try await old.exportCloudData() }
        XCTAssertEqual(old.phase, .idle)
        let stepped = SyncService(store: a.store, client: try client(Line(), stale, base: Self.controlled), auth: SyncSignIn(signIn: {}, stepUp: { _ in stale.signInAge = 0 }, signOut: {}))
        let e = try await stepped.exportCloudData(); XCTAssertEqual(e.records.count, 1)
    }

    func testAccountDeletionFreezesAtOnceAndPurges() async throws {
        try await requireServer(Self.controlled)
        let user = newUser(), (a, _) = try device(user), (b, _) = try device(user)
        a.store.updateGoal(Goal(id: "g", title: "Kept", target: .rupees(1), allocated: .zero, targetDate: nil)); try await a.turnOn(); try await b.turnOn()
        try await a.sync.deleteAccount()
        XCTAssertEqual(a.sync.phase, .off); XCTAssertNil(a.store.sync); XCTAssertEqual(a.store.data.goals.count, 1)
        b.store.updateGoal(Goal(id: "late", title: "Late", target: .rupees(1), allocated: .zero, targetDate: nil)); await b.run()
        XCTAssertEqual(b.sync.phase, .failed(.accountUnavailable)); XCTAssertEqual(b.outbox.count, 1); XCTAssertEqual(b.store.data.goals.count, 2)
        try await purge()
        await assertThrows(APIError.forbidden(.accountDeleted)) { _ = try await a.client.send(Endpoints.me) }
    }
}
#endif
