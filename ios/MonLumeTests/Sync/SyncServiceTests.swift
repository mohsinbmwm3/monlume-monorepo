import XCTest
@testable import MonLume

@MainActor
final class SyncServiceTests: XCTestCase {
    let server = FakeSyncServer()
    func device() throws -> TestDevice { try TestDevice(self, server: server) }
    func goal(_ id: String, _ title: String = "Trip", _ paise: Int64 = 100_00) -> Goal { Goal(id: id, title: title, target: Money(paise: paise), allocated: .zero, targetDate: nil) }
    func goalJSON(_ title: String, _ target: String = "10000") -> [String: Any] { ["title": title, "currency": "INR", "targetMinor": target, "allocatedMinor": "0"] }

    // MARK: Consent and upload decision

    func testNothingIsSentBeforeConsentAndTheUploadDecision() async throws {
        let a = try device()
        a.store.updateCash(.rupees(500)); await a.run()
        XCTAssertEqual(server.log, [])
        await assertThrows(SyncServiceError.consentNotAcknowledged) { try await a.sync.enableSync(acknowledgingServerReadable: false) }
        XCTAssertEqual(server.log, [])
        try await a.sync.enableSync(acknowledgingServerReadable: true)
        XCTAssertEqual(a.sync.phase, .needsUploadDecision)
        a.store.updateCash(.rupees(600)); await a.run()
        XCTAssertTrue(a.outbox.isEmpty); XCTAssertEqual(server.count("POST /v1/sync/push"), 0); XCTAssertEqual(server.count("GET /v1/sync/snapshot"), 0)
    }

    func testSyncRefusesDemoDataAndUnencryptedStorage() async throws {
        let a = try device()
        a.store.startDemo()
        await assertThrows(SyncServiceError.demoData) { try await a.sync.enableSync(acknowledgingServerReadable: true) }
        let dir = TestSupport.tempStore(self); try dir.prepare()
        let plain = AppStore(repo: PlainRepo()); plain.startEmpty()
        let s = SyncService(store: plain, client: NetTest.client(server, retry: .none))
        await assertThrows(SyncServiceError.vaultRequired) { try await s.enableSync(acknowledgingServerReadable: true) }
        XCTAssertEqual(server.log, [])
    }

    func testANewerConsentTextNeedsAnAppUpdate() async throws {
        server.requiredConsent = 2
        let a = try device()
        await assertThrows(APIError.consentOutdated) { try await a.sync.enableSync(acknowledgingServerReadable: true) }
        XCTAssertEqual(server.count("PUT /v1/sync/consent"), 0)
    }

    func testDownloadOnlyNeverUploadsAndNeverOverwritesLocalEdits() async throws {
        server.mine.state = "enabled"; server.put("goal", "g1", goalJSON("Cloud")); server.put("goal", "g2", goalJSON("Two"))
        let a = try device()
        a.store.updateGoal(goal("mine", "Private"))
        try await a.turnOn(upload: false)
        XCTAssertEqual(Set(a.store.data.goals.map(\.id)), ["mine", "g1", "g2"])
        a.store.updateGoal(goal("g1", "Edited here"))
        server.put("goal", "g1", goalJSON("Cloud again")); server.put("goal", "g2", goalJSON("Two again"))
        await a.run()
        XCTAssertEqual(a.store.data.goals.first { $0.id == "g1" }?.title, "Edited here")
        XCTAssertEqual(a.store.data.goals.first { $0.id == "g2" }?.title, "Two again")
        XCTAssertEqual(server.pushed.count, 0)
    }

    func testUploadingAfterDownloadOnlyNeverReplacesNewerCloudEdits() async throws {
        for otherDeviceTurnedItOff in [false, true] {
            let server = FakeSyncServer(); server.mine.state = "enabled"
            server.put("goal", "g1", goalJSON("Cloud")); server.put("goal", "g2", goalJSON("Two")); server.put("goal", "g3", goalJSON("Three"))
            let a = try TestDevice(self, server: server)
            try await a.turnOn(upload: false)
            a.store.updateGoal(goal("g1", "Edited here"))
            server.put("goal", "g1", goalJSON("Newer in the cloud")); await a.run()                   // now this device knows the newer version
            if otherDeviceTurnedItOff { server.mine.state = "disabled"; await a.run(); XCTAssertEqual(a.sync.phase, .off); try await a.sync.enableSync(acknowledgingServerReadable: true) }
            a.sync.approveInitialUpload(true); await a.run()
            XCTAssertEqual(server.live("goal/g1")?["title"] as? String, "Newer in the cloud")
            XCTAssertEqual(a.store.sync?.conflicts.map(\.key), ["goal/g1"])                            // the user decides; identical records don't ask
            XCTAssertEqual(a.store.data.goals.first { $0.id == "g1" }?.title, "Edited here"); XCTAssertEqual(a.store.data.goals.count, 3)
            a.sync.resolve(a.store.sync!.conflicts[0].id, .keepMine); await a.run()
            XCTAssertEqual(server.live("goal/g1")?["title"] as? String, "Edited here"); XCTAssertEqual(a.sync.phase, .idle)
        }
    }

    func testAStrayDemoRecordIsNeverUploaded() async throws {
        let a = try device(); a.store.updateGoal(goal("g1"))
        a.store.data.cards = [CardAccount(id: "fictional", name: "Demo", limit: nil, remainingBilled: .rupees(5), postedUnbilled: .zero, futureEMIPrincipal: .zero, pending: .zero, dueDate: nil, provenance: .demo)]
        a.store.data.sources = [SourceDocument(id: "s", title: #"A title with "provenance":"demo" in it"#, statementDate: Date(), note: "")]
        try await a.turnOn()
        XCTAssertNotNil(server.live("goal/g1")); XCTAssertNotNil(server.live("sourceDocument/s"))
        XCTAssertFalse(server.pushed.contains { String(describing: $0["data"] ?? "").contains("provenance = demo") }); XCTAssertFalse((a.store.sync?.unsyncable ?? []).isEmpty)
        XCTAssertEqual(a.store.data.cards.count, 1)
    }

    // MARK: Push, pull, two devices

    func testTwoDevicesConverge() async throws {
        let a = try device(), b = try device()
        a.store.addCard(name: "Aurora", limit: .rupees(100_000), billed: .rupees(1234))
        a.store.updateCash(.rupees(9000))
        try await a.turnOn(); try await b.turnOn()
        XCTAssertEqual(b.store.data.cards, a.store.data.cards); XCTAssertEqual(b.store.netWorth, a.store.netWorth)
        XCTAssertEqual(a.sync.phase, .idle); XCTAssertTrue(a.outbox.isEmpty); XCTAssertTrue(b.outbox.isEmpty)

        b.store.recordPayment(.rupees(234), cardID: b.store.data.cards[0].id)
        await b.run(); await a.run()
        XCTAssertEqual(a.store.data.cards[0].remainingBilled, .rupees(1000)); XCTAssertEqual(a.store.data.entries.count, 1)
        XCTAssertEqual(a.store.exposure, b.store.exposure)
        let pushes = server.count("POST /v1/sync/push")
        await a.run(); await b.run()
        XCTAssertEqual(server.count("POST /v1/sync/push"), pushes)                   // converged: nothing bounces back and forth
    }

    func testLargeUploadsAreSplitAndPagesAreFollowed() async throws {
        server.pageSize = 7
        let a = try device(), b = try device()
        for i in 0..<60 { a.store.data.goals.append(goal("g\(i)")) }
        a.store.save()
        try await a.turnOn()
        XCTAssertEqual(server.count("POST /v1/sync/push"), 3)
        try await b.turnOn()
        XCTAssertEqual(b.store.data.goals.count, 60); XCTAssertGreaterThan(server.count("GET /v1/sync/snapshot"), 8)
        for i in 0..<20 { a.store.updateGoal(goal("g\(i)", "New")) }
        await a.run()
        let before = server.count("GET /v1/sync/pull")
        await b.run()
        XCTAssertEqual(b.store.data.goals.filter { $0.title == "New" }.count, 20); XCTAssertGreaterThanOrEqual(server.count("GET /v1/sync/pull") - before, 3)
    }

    func testDeletionReachesTheOtherDeviceAndItsIDIsNotReused() async throws {
        let a = try device(), b = try device()
        a.store.updateGoal(goal("g1")); try await a.turnOn(); try await b.turnOn()
        a.store.data.goals = []; a.store.save(); await a.run(); await b.run()
        XCTAssertNil(server.live("goal/g1")); XCTAssertTrue(b.store.data.goals.isEmpty)
        b.store.updateGoal(goal("g1")); await b.run()
        XCTAssertNil(server.live("goal/g1")); XCTAssertEqual(b.store.sync?.unsyncable, ["goal/g1"])
        await b.run(); XCTAssertEqual(b.store.data.goals.map(\.id), ["g1"])        // kept here, and said so
    }

    func testRecordsTheAppCannotShowSurviveOnTheServer() async throws {
        server.mine.state = "enabled"
        server.put("loan", "home", ["name": "Home", "currency": "INR", "remainingPrincipalMinor": "500", "provenance": "manual"])
        let a = try device(); try await a.turnOn()
        a.store.updateCash(.rupees(1)); await a.run()
        XCTAssertNotNil(server.live("loan/home")); XCTAssertEqual(a.store.sync?.remoteOnly.keys.sorted(), ["loan/home"])
    }

    func testServerOnlyFieldsSurviveALocalEdit() async throws {
        server.mine.state = "enabled"
        server.put("creditCard", "c", ["name": "Old", "issuer": "Fictional Bank", "maskedSuffix": "4321", "currency": "INR", "limitGroupId": "grp"])
        let a = try device(); try await a.turnOn()
        var c = a.store.data.cards[0]; c.name = "New"; a.store.updateCard(c); await a.run()
        XCTAssertEqual(server.live("creditCard/c") as NSDictionary?, ["name": "New", "issuer": "Fictional Bank", "maskedSuffix": "4321", "currency": "INR", "limitGroupId": "grp"])
    }

    // MARK: Outbox durability, duplicates and crashes

    func testTheOutboxIsEncryptedAndSurvivesARelaunch() async throws {
        let a = try device(); try await a.turnOn()
        server.offline = true
        a.store.updateGoal(goal("g1", TestSupport.marker)); await a.run()
        XCTAssertEqual(a.sync.phase, .failed(.offline))
        let id = try XCTUnwrap(a.outbox.first?.id)
        for b in try TestSupport.allBytes(a.files) { XCTAssertNil(b.range(of: Data(TestSupport.marker.utf8))); XCTAssertNil(b.range(of: Data(id.utf8))) }
        a.relaunch()
        XCTAssertEqual(a.outbox.map(\.id), [id]); XCTAssertEqual(a.store.data.goals.first?.title, TestSupport.marker)
        server.offline = false; await a.run()
        XCTAssertEqual(server.live("goal/g1")?["title"] as? String, TestSupport.marker); XCTAssertTrue(a.outbox.isEmpty)
    }

    func testALostAnswerIsResentWithTheSameIDAndAppliedOnce() async throws {
        let a = try device(); try await a.turnOn()
        server.loseAnswers = 1
        a.store.updateGoal(goal("g1")); await a.run()
        XCTAssertEqual(a.outbox.map(\.sentOnce), [true])
        a.relaunch()                                                       // crash before the answer
        a.store.updateGoal(goal("g1", "Edited meanwhile"))
        XCTAssertEqual(a.outbox.count, 1)                                  // the sent entry is frozen
        await a.run()
        let ids = server.pushed.filter { $0["recordId"] as? String == "g1" }.compactMap { $0["mutationId"] as? String }
        XCTAssertEqual(ids.count, 3); XCTAssertEqual(ids[0], ids[1]); XCTAssertNotEqual(ids[1], ids[2])
        XCTAssertEqual(server.mine.records["goal/g1"]?.version, 2); XCTAssertEqual(server.live("goal/g1")?["title"] as? String, "Edited meanwhile")
        XCTAssertTrue(a.outbox.isEmpty); XCTAssertEqual(a.sync.phase, .idle)
    }

    func testRepeatedEditsCoalesceUntilSent() async throws {
        let a = try device(); try await a.turnOn(); server.offline = true
        for i in 1...5 { a.store.updateGoal(goal("g1", "v\(i)")) }
        XCTAssertEqual(a.outbox.count, 1)
        a.store.data.goals = []; a.store.save()
        XCTAssertTrue(a.outbox.isEmpty)                                    // created and deleted before ever being sent
    }

    func testNothingIsSentIfTheSentMarkCannotBeSaved() async throws {
        let repo = FlakyRepo()
        let store = AppStore(repo: repo); store.startEmpty()
        let s = SyncService(store: store, client: NetTest.client(server, retry: .none))
        try await s.enableSync(acknowledgingServerReadable: true); s.approveInitialUpload(true)
        store.updateGoal(goal("g1"))
        repo.failing = true
        s.syncNow(); await s.waitUntilIdle()
        XCTAssertEqual(server.count("POST /v1/sync/push"), 0); XCTAssertEqual(s.phase, .failed(.notSaved))
        repo.failing = false
        s.syncNow(); await s.waitUntilIdle()
        XCTAssertNotNil(server.live("goal/g1")); XCTAssertEqual(s.phase, .idle)
    }

    func testAnInterruptedDownloadResumesFromTheLastSavedPage() async throws {
        server.pageSize = 2
        let a = try device(); try await a.turnOn()
        for i in 0..<6 { server.put("goal", "g\(i)", goalJSON("n\(i)")) }
        var pulls = 0
        server.onRequest = { [server] in if $0 == "GET /v1/sync/pull" { pulls += 1; if pulls == 2 { server.offline = true } } }
        await a.run()
        XCTAssertEqual(a.store.data.goals.count, 2)
        a.relaunch(); server.onRequest = nil; server.offline = false
        XCTAssertEqual(a.store.data.goals.count, 2); XCTAssertNotNil(a.store.sync?.cursor)
        await a.run()
        XCTAssertEqual(a.store.data.goals.count, 6); XCTAssertEqual(server.count("GET /v1/sync/snapshot"), 1)
    }

    func testCancellingMidFlightLosesNothing() async throws {
        let a = try device(); try await a.turnOn()
        a.store.updateGoal(goal("g1"))
        server.onRequest = { [weak a] in if $0 == "POST /v1/sync/push" { DispatchQueue.main.sync { MainActor.assumeIsolated { a?.sync.cancel() } } } }
        a.sync.syncNow()
        for _ in 0..<200 where a.sync.isBusy { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(a.outbox.count, 1); server.onRequest = nil
        await a.run()
        XCTAssertEqual(server.mine.records["goal/g1"]?.version, 1); XCTAssertTrue(a.outbox.isEmpty)
    }

    // MARK: Rejections and contention

    func testARejectedChangeStopsRetryingUntilItIsEdited() async throws {
        let a = try device(); try await a.turnOn()
        server.reject["g1"] = "INVALID_DATA"
        a.store.updateGoal(goal("g1")); await a.run(); await a.run()
        XCTAssertEqual(server.pushed.filter { $0["recordId"] as? String == "g1" }.count, 1)
        XCTAssertEqual(a.store.sync?.rejected.map(\.rejectedCode), ["INVALID_DATA"])
        server.reject = [:]
        a.store.updateGoal(goal("g1", "Fixed")); await a.run()
        XCTAssertNotNil(server.live("goal/g1")); XCTAssertEqual(a.store.sync?.rejected.count, 0)
    }

    func testContentionIsRetriedNotShownAsAConflict() async throws {
        let a = try device(); try await a.turnOn()
        server.contention = 1
        a.store.updateGoal(goal("g1")); await a.run()
        XCTAssertNotNil(server.live("goal/g1")); XCTAssertEqual(a.sync.phase, .idle)
        server.contention = 99
        a.store.updateGoal(goal("g1", "x")); await a.run()
        XCTAssertEqual(a.sync.phase, .failed(.serverProblem)); XCTAssertEqual(a.outbox.count, 1); XCTAssertEqual(a.store.sync?.conflicts.count, 0)
    }

    func testAnOversizedRecordDoesNotBlockTheRest() async throws {
        let a = try device()
        a.store.data.sources = [SourceDocument(id: "huge", title: "Huge", statementDate: Date(), note: String(repeating: "x", count: 140_000))]
        a.store.updateGoal(goal("g1"))
        try await a.turnOn()
        XCTAssertNotNil(server.live("goal/g1")); XCTAssertEqual(a.store.sync?.rejected.map(\.rejectedCode), ["TOO_LARGE"])
    }

    // MARK: Conflicts

    private func conflicted() async throws -> (TestDevice, SyncMetadata.Conflict) {
        let a = try device(); a.store.updateGoal(goal("g1", "Base")); try await a.turnOn()
        server.put("goal", "g1", goalJSON("Theirs"))
        a.store.updateGoal(goal("g1", "Mine")); await a.run()
        return (a, try XCTUnwrap(a.store.sync?.conflicts.first))
    }
    func testAConflictKeepsBothSidesUntilTheUserDecides() async throws {
        let (a, c) = try await conflicted()
        XCTAssertEqual(a.sync.phase, .blocked(.conflicts(1))); XCTAssertEqual(c.code, "VERSION_CONFLICT")
        XCTAssertEqual(a.store.data.goals[0].title, "Mine"); XCTAssertEqual(server.live("goal/g1")?["title"] as? String, "Theirs")
        await a.run(); a.relaunch()
        XCTAssertEqual(a.store.sync?.conflicts.count, 1); XCTAssertEqual(a.store.data.goals[0].title, "Mine")
    }
    func testKeepMine() async throws {
        let (a, c) = try await conflicted()
        a.sync.resolve(c.id, .keepMine); await a.run()
        XCTAssertEqual(server.live("goal/g1")?["title"] as? String, "Mine"); XCTAssertEqual(server.mine.records["goal/g1"]?.version, 3); XCTAssertEqual(a.sync.phase, .idle)
    }
    func testKeepCloudVersion() async throws {
        let (a, c) = try await conflicted()
        a.sync.resolve(c.id, .keepServer); await a.run()
        XCTAssertEqual(a.store.data.goals[0].title, "Theirs"); XCTAssertEqual(server.mine.records["goal/g1"]?.version, 2); XCTAssertEqual(a.sync.phase, .idle)
    }
    func testEditingARecordDeletedElsewhere() async throws {
        for keep in [true, false] {
            server.tenants = [:]
            let a = try device()
            a.store.updateCash(.rupees(50)); a.store.addCard(name: "Card", limit: nil, billed: .rupees(10)); a.store.recordPayment(.rupees(1), cardID: a.store.data.cards[0].id)
            try await a.turnOn()
            let old = a.store.data.cards[0].id
            server.put("creditCard", old, nil)
            var c = a.store.data.cards[0]; c.name = "Edited"; a.store.updateCard(c); await a.run()
            let conflict = try XCTUnwrap(a.store.sync?.conflicts.first { $0.key == "creditCard/\(old)" })
            XCTAssertTrue(conflict.serverDeleted)
            a.sync.resolve(conflict.id, keep ? .keepMine : .keepServer); await a.run()
            XCTAssertNil(server.live("creditCard/\(old)"))
            if keep {
                let new = try XCTUnwrap(a.store.data.cards.first)
                XCTAssertNotEqual(new.id, old); XCTAssertEqual(new.name, "Edited"); XCTAssertEqual(new.remainingBilled, .rupees(9))
                XCTAssertEqual(server.live("creditCard/\(new.id)")?["name"] as? String, "Edited")
                XCTAssertEqual(a.store.data.entries.map(\.cardID), [new.id])
                XCTAssertEqual(server.live("cardTransaction/\(a.store.data.entries[0].id)")?["cardId"] as? String, new.id)
            } else { XCTAssertTrue(a.store.data.cards.isEmpty) }
            XCTAssertEqual(a.store.sync?.conflicts.count, 0)
        }
    }
    func testIdenticalContentIsNotAConflict() async throws {
        let a = try device(), b = try device()
        a.store.updateGoal(goal("g1")); b.store.updateGoal(goal("g1"))
        try await a.turnOn(); try await b.turnOn()
        XCTAssertEqual(b.store.sync?.conflicts.count, 0); XCTAssertEqual(server.mine.records["goal/g1"]?.version, 1)
    }

    // MARK: Cursor and resync

    func testAnUnreadableCursorRebuildsFromASnapshotAndNoticesDeletions() async throws {
        let a = try device(); a.store.updateGoal(goal("g1")); a.store.updateGoal(goal("g2")); try await a.turnOn()
        server.put("goal", "g1", nil); server.cursorKey = "rotated"
        a.store.updateGoal(goal("g3")); await a.run()
        XCTAssertEqual(Set(a.store.data.goals.map(\.id)), ["g2", "g3"]); XCTAssertEqual(a.sync.phase, .idle)
        XCTAssertEqual(server.count("GET /v1/sync/snapshot"), 2)
        let cursor = a.store.sync?.cursor; a.relaunch(); XCTAssertEqual(a.store.sync?.cursor, cursor)
    }

    func testAServerThatLostItsHistoryNeverDeletesLocalData() async throws {
        let a = try device(); a.store.updateGoal(goal("g1")); try await a.turnOn()
        var t = FakeSyncServer.Tenant(); t.state = "enabled"; server.mine = t; server.cursorKey = "k2"      // restarted empty, same epoch
        await a.run()
        XCTAssertEqual(a.store.data.goals.map(\.id), ["g1"]); XCTAssertEqual(a.sync.phase, .needsUploadDecision)
        a.sync.approveInitialUpload(true); await a.run()
        XCTAssertNotNil(server.live("goal/g1")); XCTAssertEqual(a.sync.phase, .idle)
    }

    // MARK: Lifecycle

    func testCloudWipeKeepsLocalDataAndAsksAgain() async throws {
        let a = try device(), b = try device()
        a.store.updateGoal(goal("g1")); try await a.turnOn(); try await b.turnOn()
        try await a.sync.wipeCloud()
        XCTAssertEqual(a.sync.phase, .blocked(.wipePending)); XCTAssertEqual(a.store.data.goals.count, 1)
        a.store.updateGoal(goal("g2")); await a.run()
        XCTAssertEqual(a.sync.phase, .blocked(.wipePending)); XCTAssertEqual(server.live("goal/g2")?.count, nil)
        await assertThrows(APIError.wipeInProgress) { try await a.sync.enableSync(acknowledgingServerReadable: true) }
        server.finishWipe()
        await a.run(); XCTAssertEqual(a.sync.phase, .off)
        await b.run(); XCTAssertEqual(b.sync.phase, .off); XCTAssertEqual(b.store.data.goals.map(\.id), ["g1"])    // the other device keeps its data too
        try await a.sync.enableSync(acknowledgingServerReadable: true)
        XCTAssertEqual(a.sync.phase, .needsUploadDecision); XCTAssertTrue(server.mine.records.isEmpty)
        a.sync.approveInitialUpload(true); await a.run()
        XCTAssertNotNil(server.live("goal/g1")); XCTAssertNotNil(server.live("goal/g2"))
    }

    func testWithdrawingConsentWorksOfflineAndIsFinishedLater() async throws {
        let a = try device(); a.store.updateGoal(goal("g1")); try await a.turnOn()
        server.offline = true
        await assertThrows(APIError.offline) { try await a.sync.withdrawConsent() }
        XCTAssertEqual(a.sync.phase, .blocked(.withdrawalPending)); XCTAssertEqual(a.store.data.goals.count, 1)
        a.relaunch(); server.offline = false
        a.store.updateGoal(goal("g2")); await a.run()
        XCTAssertEqual(server.mine.state, "disabled"); XCTAssertEqual(a.sync.phase, .off); XCTAssertNil(server.live("goal/g2")); XCTAssertNotNil(server.live("goal/g1"))
        // Turning it back on doesn't flag unchanged records as conflicts.
        try await a.turnOn()
        XCTAssertEqual(a.store.sync?.conflicts.count, 0); XCTAssertNotNil(server.live("goal/g2")); XCTAssertEqual(server.mine.records["goal/g1"]?.version, 1)
    }

    func testAccountsNeverMix() async throws {
        let a = try device(); a.store.updateGoal(goal("g1", "User A")); try await a.turnOn()
        server.user = "user-b"
        a.store.updateGoal(goal("g2")); await a.run()
        XCTAssertEqual(a.sync.phase, .blocked(.accountMismatch))
        await assertThrows(SyncServiceError.accountMismatch) { try await a.sync.wipeCloud() }
        await assertThrows(SyncServiceError.accountMismatch) { try await a.sync.enableSync(acknowledgingServerReadable: true) }
        await assertThrows(SyncServiceError.accountMismatch) { try await a.sync.withdrawConsent() }
        await assertThrows(SyncServiceError.accountMismatch) { try await a.sync.deleteAccount() }
        XCTAssertNil(server.tenants["user-b"])                                      // nothing was changed in the other account

        try await a.sync.unlinkAccount()
        XCTAssertEqual(a.sync.phase, .off); XCTAssertNil(a.store.sync); XCTAssertEqual(a.store.data.goals.count, 2)
        try await a.turnOn(upload: false)
        XCTAssertEqual(server.mine.records.count, 0); XCTAssertEqual(server.tenants["user-a"]?.records.count, 1)
    }

    func testAccountDeletionStopsSyncAndKeepsLocalData() async throws {
        let a = try device(); a.store.updateGoal(goal("g1")); try await a.turnOn()
        try await a.sync.deleteAccount()
        XCTAssertEqual(server.mine.status, "deletion_pending"); XCTAssertEqual(a.sync.phase, .off); XCTAssertEqual(a.store.data.goals.count, 1)
        await assertThrows(APIError.forbidden(.accountFrozen)) { try await a.sync.enableSync(acknowledgingServerReadable: true) }
    }

    func testSensitiveRequestsStepUpOnceAndRecheckTheAccount() async throws {
        let a = try device(); try await a.turnOn()
        server.status = ("DELETE /v1/sync/data", 403, "REAUTH_REQUIRED")
        await assertThrows(APIError.forbidden(.reauthRequired)) { try await a.sync.wipeCloud() }
        XCTAssertEqual(a.sync.phase, .idle); XCTAssertNotNil(a.store.sync?.cursor)                         // refused: nothing changed here
        var asked: [[String]] = [], ended = 0
        let server = self.server
        let s = SyncService(store: a.store, client: a.client, auth: SyncSignIn(signIn: {}, stepUp: { asked.append($0); server.status = nil; server.user = "someone-else" }, signOut: {}, endStepUp: { ended += 1 }))
        await assertThrows(SyncServiceError.accountMismatch) { try await s.wipeCloud() }                     // stepped up as somebody else
        XCTAssertNil(server.tenants["someone-else"])
        server.user = "user-a"; server.status = ("DELETE /v1/sync/data", 403, "REAUTH_REQUIRED")
        let link = a.store.sync
        let locked = SyncService(store: a.store, client: a.client, auth: SyncSignIn(signIn: {}, stepUp: { _ in a.store.sync = nil; server.status = nil; server.user = "someone-else" }, signOut: {}))
        await assertThrows(SyncServiceError.accountMismatch) { try await locked.wipeCloud() }                // even if the vault locked meanwhile
        XCTAssertNil(server.tenants["someone-else"]); a.store.sync = link
        server.user = "user-a"; server.status = ("DELETE /v1/sync/data", 403, "REAUTH_REQUIRED")
        let s2 = SyncService(store: a.store, client: a.client, auth: SyncSignIn(signIn: {}, stepUp: { asked.append($0); server.status = nil }, signOut: {}, endStepUp: { ended += 1 }))
        try await s2.wipeCloud()
        XCTAssertEqual(asked, [["monlume/read", "monlume/write"], ["monlume/read", "monlume/write"]]); XCTAssertEqual(ended, 2); XCTAssertTrue(server.mine.wipePending)
    }

    func testReplacingAllLocalDataUnlinksInsteadOfDeletingTheCloudCopy() async throws {
        let a = try device(); a.store.updateGoal(goal("g1")); try await a.turnOn()
        a.store.startEmpty(); await a.run()
        XCTAssertNil(a.store.sync); XCTAssertNotNil(server.live("goal/g1"))
    }

    func testMetadataSavedByAnOlderVersionStillLoads() throws {
        var o = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(SyncMetadata())) as? [String: Any])
        o["revision"] = nil; o["withdrawalPending"] = nil
        XCTAssertEqual(try JSONDecoder().decode(SyncMetadata.self, from: JSONSerialization.data(withJSONObject: o)), SyncMetadata())
    }
}

func assertThrows<E: Error & Equatable>(_ expected: E, file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void) async {
    do { try await work(); XCTFail("expected \(expected)", file: file, line: line) }
    catch { XCTAssertEqual(error as? E, expected, "got \(error)", file: file, line: line) }
}

private final class PlainRepo: FinanceRepository {
    func load() -> LoadOutcome { .empty }
    func save(_ state: PersistedState) throws {}
    func setAsideUnreadable() throws -> String { "" }
    func wipe() throws {}
}
private final class FlakyRepo: FinanceRepository {
    var failing = false
    var encryptsAtRest: Bool { true }
    func load() -> LoadOutcome { .empty }
    func save(_ state: PersistedState) throws { if failing { throw CocoaError(.fileWriteOutOfSpace) } }
    func setAsideUnreadable() throws -> String { "" }
    func wipe() throws {}
}
