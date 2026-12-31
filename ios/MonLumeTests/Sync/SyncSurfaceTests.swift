import XCTest
@testable import MonLume

/// Status codes, export, reconciliation and what the dashboards say.
@MainActor
final class SyncSurfaceTests: XCTestCase {
    func err(_ status: Int, _ code: String) -> MockTransport.Step { MockTransport.json(status, #"{"error":{"code":"\#(code)","message":"m","requestId":"r"}}"#) }

    func testDocumentedSuccessStatusesAreAcceptedAndOthersAreNot() async throws {
        let ok = NetTest.client(MockTransport([MockTransport.json(202, #"{"status":"scheduled","syncDisabled":true}"#), MockTransport.json(202, #"{"status":"x","accessFrozen":true}"#),
                                               .response(status: 201, body: try Fixture.docs("export.created"), headers: [:])]), retry: .none)
        _ = try await ok.send(Endpoints.wipeCloudData); _ = try await ok.send(Endpoints.deleteAccount)
        let job = try await ok.send(Endpoints.createExport); XCTAssertFalse(job.exportId.isEmpty)
        let odd = NetTest.client(MockTransport([MockTransport.json(202, #"{"status":"ok"}"#)]), retry: .none)
        do { _ = try await odd.send(NetTest.pingEndpoint(auth: false)); XCTFail() } catch {}
    }

    func testLifecycleErrorsAreTold() async throws {
        let cases: [(Int, String, APIError)] = [(409, "WIPE_IN_PROGRESS", .wipeInProgress), (400, "CONSENT_VERSION_MISMATCH", .consentOutdated), (400, "INVALID_CURSOR", .resyncRequired),
                                                (410, "RESYNC_REQUIRED", .resyncRequired), (410, "EXPORT_EXPIRED", .exportExpired), (403, "REAUTH_REQUIRED", .forbidden(.reauthRequired))]
        for (s, c, e) in cases { await assertThrows(e) { _ = try await NetTest.client(MockTransport([self.err(s, c)]), retry: .none).send(Endpoints.me) } }
    }

    // MARK: Export

    private func exporting(_ pages: [Data]) throws -> (SyncService, AppStore) {
        let me = #"{"user":{"userId":"\#(try exportUser())","status":"active","createdAt":"2026-12-31T00:00:00.000Z"},"sync":{"state":"enabled","epoch":1,"wipePending":false},"capabilities":{},"schemaVersion":1,"supportedSchemaVersions":[1],"limits":{"maxMutationsPerBatch":25,"maxRequestBytes":1,"maxPageSize":100,"maxRecords":1}}"#
        let t = MockTransport([MockTransport.json(200, me), .response(status: 201, body: try job(), headers: [:])] + pages.map { .response(status: 200, body: $0, headers: [:]) })
        let d = try TestDevice(self, client: NetTest.client(t, retry: .none))
        d.store.sync = SyncMetadata(accountID: try exportUser(), enabled: true); d.store.save()
        devices.append(d)
        return (d.sync, d.store)
    }
    private var devices: [TestDevice] = []
    private func exportUser() throws -> String { ((try page()["manifest"] as! [String: Any])["account"] as! [String: Any])["userId"] as! String }
    private func page() throws -> [String: Any] { try JSONSerialization.jsonObject(with: Fixture.docs("export.page")) as! [String: Any] }
    private func job() throws -> Data {
        var j = try JSONSerialization.jsonObject(with: Fixture.docs("export.created")) as! [String: Any]
        j["exportId"] = (try page()["manifest"] as! [String: Any])["exportId"]
        return try JSONSerialization.data(withJSONObject: j)
    }
    /// The example's records spread over two pages, with a manifest that agrees with them.
    private func pages(claiming extra: Int = 0) throws -> [Data] {
        var p = try page(), m = p["manifest"] as! [String: Any]
        let first = (p["records"] as! [[String: Any]])[0]; var second = first; second["recordId"] = "second"
        m["recordCount"] = 2 + extra; m["currentRevision"] = m["revisionAtCreation"]; p["manifest"] = m
        p["records"] = [first]; p["hasMore"] = true; p["nextCursor"] = "c2"
        var q = p; q["records"] = [first, second]; q["hasMore"] = false; q["nextCursor"] = NSNull()      // overlaps: a record moved between pages
        return [try JSONSerialization.data(withJSONObject: p), try JSONSerialization.data(withJSONObject: q)]
    }

    func testExportCollectsEveryPageOnceAndKeepsAmountsExact() async throws {
        let e = try await exporting(try pages()).0.exportCloudData()
        XCTAssertEqual(e.records.count, 2)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: e.json()) as? [String: Any]), out = try XCTUnwrap(json["records"] as? [[String: Any]])
        XCTAssertEqual(json["format"] as? String, "monlume-cloud-export-v1")
        XCTAssertEqual(out[0]["data"] as? NSDictionary, (try page()["records"] as! [[String: Any]])[0]["data"] as? NSDictionary)
    }
    func testExportsLeftBehindAreRemovedAtLaunch() throws {
        let dir = TestSupport.tempStore(self).directory; try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for p in ["monlume-export", "monlume-cloud-export"] { _ = try ExportFile.write(Data("{}".utf8), prefix: p, directory: dir) }
        try Data().write(to: dir.appendingPathComponent("something-else.json"))
        ExportFile.sweep(directory: dir)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["something-else.json"])
    }
    func testAnIncompleteExportIsDiscarded() async throws {
        let s = try exporting(try pages(claiming: 1)).0
        await assertThrows(SyncServiceError.incompleteExport) { _ = try await s.exportCloudData() }
    }
    func testTheDailyExportLimitIsNotReportedAsAMomentaryProblem() async throws {
        let me = #"{"user":{"userId":"\#(try exportUser())","status":"active","createdAt":"2026-12-31T00:00:00.000Z"},"sync":{"state":"enabled","epoch":1,"wipePending":false},"capabilities":{},"schemaVersion":1,"supportedSchemaVersions":[1],"limits":{"maxMutationsPerBatch":25,"maxRequestBytes":1,"maxPageSize":100,"maxRecords":1}}"#
        let d = try TestDevice(self, client: NetTest.client(MockTransport([MockTransport.json(200, me), MockTransport.json(429, #"{"error":{"code":"RATE_LIMITED","message":"x","requestId":"r"}}"#)]), retry: .none))
        d.store.sync = SyncMetadata(accountID: try exportUser(), enabled: true); d.store.save()
        await assertThrows(SyncServiceError.exportLimitReached) { _ = try await d.sync.exportCloudData() }
    }
    func testExportFilesAreRemovedWhenDiscarded() throws {
        let url = try ExportFile.write(Data("x".utf8), prefix: "t")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path)); ExportFile.discard(url); XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Reconciliation

    func testReconciliationExampleDecodes() throws {
        let r = try JSONDecoder().decode(ReconciliationDTO.self, from: Fixture.docs("reconciliation"))
        XCTAssertFalse(r.results.isEmpty)
        for x in r.results { XCTAssertNotNil(Reconciliation.Status(rawValue: x.status), x.status) }
    }
    func testComparisonFindsEveryKindOfDifference() throws {
        let local = Reconciliation.reconcile(DemoSeed.make().statements)
        func dto(_ r: Reconciliation.Result) -> ReconciliationDTO.Result {
            let t = r.totals; func m(_ x: Money) -> MinorString { MinorString(x) }
            return .init(statementId: r.statementID, cardId: r.cardID, status: r.status.rawValue, computedClosingMinor: m(t.computedClosing), printedClosingMinor: m(r.printedClosing),
                         differenceMinor: m(r.closingDifference), openingDifferenceMinor: r.openingDifference.map(m), missingMonthsBefore: r.missingMonthsBefore, gapDifferenceMinor: r.gapDifference.map(m),
                         estimatedLineCount: r.estimatedLineCount, issues: [], totals: .init(purchasesMinor: m(t.purchases), paymentsMinor: m(t.payments), refundsMinor: m(t.refunds), interestMinor: m(t.interest),
                         feesMinor: m(t.fees), taxesMinor: m(t.taxes), reversalsMinor: m(t.reversals), emiConversionsMinor: m(t.emiConversions), emiInstalmentsMinor: m(t.emiInstalments),
                         adjustmentsDebitMinor: m(t.adjustmentsDebit), adjustmentsCreditMinor: m(t.adjustmentsCredit)))
        }
        var server = local.map(dto)
        XCTAssertTrue(CloudReconciliation.compare(local: local, server: server).allSatisfy { $0.outcome == .agrees })
        server[0].totals.feesMinor = MinorString(local[0].totals.fees.paise + 1); server[1].statementId = "elsewhere"
        let out = Dictionary(uniqueKeysWithValues: CloudReconciliation.compare(local: local, server: server).map { ($0.statementID, $0.outcome) })
        XCTAssertEqual(out[local[0].statementID], .differs([.totals])); XCTAssertEqual(out[local[1].statementID], .onlyOnDevice); XCTAssertEqual(out["elsewhere"], .onlyInCloud)
    }

    // MARK: Status line

    func testStatusLineCoversEveryState() {
        func text(_ p: SyncPhase, _ pending: Int = 0, _ rejected: Int = 0, _ last: Date? = nil) -> String? { SyncStatusSummary.make(phase: p, pending: pending, rejected: rejected, lastSyncAt: last)?.text }
        XCTAssertNil(text(.off)); XCTAssertNil(text(.blocked(.locked)))
        XCTAssertEqual(text(.syncing("Downloading changes")), "Downloading changes")
        XCTAssertEqual(text(.failed(.offline)), "Offline. Showing this device's data"); XCTAssertEqual(text(.failed(.offline), 2), "Offline. 2 changes waiting")
        XCTAssertEqual(text(.idle, 1), "1 change waiting to upload"); XCTAssertEqual(text(.idle, 0, 1), "1 change couldn't be synced"); XCTAssertEqual(text(.idle), "Not synced yet")
        XCTAssertEqual(text(.idle, 0, 0, Date())?.hasPrefix("Synced "), true)
        XCTAssertEqual(text(.blocked(.conflicts(2))), "2 changes need your decision"); XCTAssertEqual(text(.failed(.signInAgain)), IntegrationFailure.signInAgain.message)
        for p in [SyncPhase.needsUploadDecision, .blocked(.accountMismatch), .blocked(.wipePending), .blocked(.withdrawalPending)] { XCTAssertNotNil(text(p)) }
    }

    // MARK: Vault

    func testWipingThenSavingTheSameDataLeavesAReadableVault() throws {
        let files = TestSupport.tempStore(self); try files.prepare(); let ring = TestSupport.keyring().0
        let repo = TestDevice.repo(files, ring), state = PersistedState(hasOnboarded: true, isDemo: false, data: DemoSeed.make(), prefs: Preferences())
        try repo.save(state); try repo.wipe(); try repo.save(state)
        guard case .loaded(let s) = TestDevice.repo(files, ring).load() else { return XCTFail("vault unreadable after wipe") }
        XCTAssertEqual(s.data.cards, state.data.cards)
    }
}

extension Fixture {
    /// Example responses that live with the backend's documentation.
    static func docs(_ name: String, file: StaticString = #filePath) throws -> Data {
        var root = URL(fileURLWithPath: "\(file)")
        for _ in 0..<4 { root = root.deletingLastPathComponent() }
        return try Data(contentsOf: root.appendingPathComponent("backend/docs/examples/\(name).response.json"))
    }
}
