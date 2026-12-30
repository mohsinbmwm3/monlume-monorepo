import XCTest
import CryptoKit
@testable import MonLume

final class MigrationTests: XCTestCase {
    func state() -> PersistedState {
        PersistedState(hasOnboarded: true, isDemo: true, data: DemoSeed.make(), prefs: Preferences())
    }
    struct Rig { var src: FileRepository; var srcStore: ProtectedFileStore; var dest: EncryptedFinanceRepository; var rs: EncryptedRecordStore; var markerStore: ProtectedFileStore; var ring: VaultKeyring }
    func rig() throws -> Rig {
        let srcStore = TestSupport.tempStore(self), vaultStore = TestSupport.tempStore(self), markerStore = TestSupport.tempStore(self)
        try srcStore.prepare(); try vaultStore.prepare(); try markerStore.prepare()
        var src = FileRepository(); src.store = srcStore; src.fileName = "monlume-state.json"; src.legacyFileName = nil
        let (ring, _) = TestSupport.keyring()
        let rs = TestSupport.recordStore(self, ring: ring, files: vaultStore)
        return Rig(src: src, srcStore: srcStore, dest: EncryptedFinanceRepository(store: rs, keyring: ring), rs: rs, markerStore: markerStore, ring: ring)
    }
    func migrator(_ r: Rig) -> PlaintextMigrator { PlaintextMigrator(source: r.src, destination: r.dest, activeMarker: r.markerStore) }

    func testMigrationCopiesVerifiesAndKeepsSourceByteIdentical() throws {
        let r = try rig(); let s = state()
        try r.src.save(s)
        let before = try r.srcStore.read("monlume-state.json")
        let report = try migrator(r).run()
        XCTAssertTrue(report.sourceRetained)
        XCTAssertGreaterThan(report.recordsWritten, 0)
        XCTAssertEqual(report.fingerprint, MigrationFingerprint(s))
        XCTAssertEqual(try r.srcStore.read("monlume-state.json"), before)          // source untouched
        guard case .loaded(let copy) = r.dest.load() else { return XCTFail("destination not readable") }
        XCTAssertEqual(MigrationFingerprint(copy), MigrationFingerprint(s))
        XCTAssertEqual(PlaintextMigrator.activeStore(in: r.markerStore), "vault")
    }

    func testFullDataEqualityNotJustFingerprint() throws {
        let r = try rig(); let s = state()
        try r.src.save(s); _ = try migrator(r).run()
        guard case .loaded(let copy) = r.dest.load() else { return XCTFail() }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try enc.encode(copy.data.cards), try enc.encode(s.data.cards))
        XCTAssertEqual(try enc.encode(copy.data.statements), try enc.encode(s.data.statements))
        XCTAssertEqual(try enc.encode(copy.data.entries), try enc.encode(s.data.entries))
    }

    func testEmptySourceMigratesNothingAndWritesNothing() throws {
        let r = try rig()
        XCTAssertThrowsError(try migrator(r).run()) { XCTAssertEqual($0 as? MigrationError, .nothingToMigrate) }
        XCTAssertFalse(r.rs.hasData)
        XCTAssertNil(PlaintextMigrator.activeStore(in: r.markerStore))
    }

    func testCorruptSourceIsNeverMigratedOrModified() throws {
        let r = try rig()
        try r.srcStore.write(Data("not json".utf8), name: "monlume-state.json")
        XCTAssertThrowsError(try migrator(r).run()) { XCTAssertEqual($0 as? MigrationError, .sourceUnreadable) }
        XCTAssertEqual(try r.srcStore.read("monlume-state.json"), Data("not json".utf8))
        XCTAssertFalse(r.rs.hasData)
        XCTAssertNil(PlaintextMigrator.activeStore(in: r.markerStore))
    }

    func testInterruptedMigrationLeavesNoActiveMarkerAndRetrySucceeds() throws {
        let r = try rig(); let s = state()
        try r.src.save(s)
        r.rs.failBeforeManifest = true
        XCTAssertThrowsError(try migrator(r).run())
        XCTAssertNil(PlaintextMigrator.activeStore(in: r.markerStore))            // plaintext stays authoritative
        XCTAssertEqual(MigrationFingerprint({ if case .loaded(let x) = r.src.load() { return x }; return s }()), MigrationFingerprint(s))
        // Next attempt starts clean: a leftover half-written vault is reported, not silently reused.
        let (ring2, _) = TestSupport.keyring()
        let freshFiles = TestSupport.tempStore(self); try freshFiles.prepare()
        let rs2 = TestSupport.recordStore(self, ring: ring2, files: freshFiles)
        let m2 = PlaintextMigrator(source: r.src, destination: EncryptedFinanceRepository(store: rs2, keyring: ring2), activeMarker: r.markerStore)
        XCTAssertNoThrow(try m2.run())
        XCTAssertEqual(PlaintextMigrator.activeStore(in: r.markerStore), "vault")
    }

    func testVerificationMismatchFailsAndWritesNoMarker() throws {
        struct LossyRepo: FinanceRepository {
            var inner: FinanceRepository
            func load() -> LoadOutcome {
                guard case .loaded(var s) = inner.load() else { return inner.load() }
                s.data.cards.removeLast(); return .loaded(s)
            }
            func save(_ state: PersistedState) throws { try inner.save(state) }
            func setAsideUnreadable() throws -> String { "" }
            func wipe() throws {}
        }
        let r = try rig()
        try r.src.save(state())
        let m = PlaintextMigrator(source: r.src, destination: LossyRepo(inner: r.dest), activeMarker: r.markerStore)
        XCTAssertThrowsError(try m.run()) {
            guard case MigrationError.destinationVerificationFailed = $0 else { return XCTFail("wrong error \($0)") }
        }
        XCTAssertNil(PlaintextMigrator.activeStore(in: r.markerStore))
    }

    func testRerunIsIdempotent() throws {
        let r = try rig(); try r.src.save(state())
        let a = try migrator(r).run(); let b = try migrator(r).run()
        XCTAssertEqual(a.fingerprint, b.fingerprint)
    }

    func testVaultFilesContainNoPlaintextAfterMigration() throws {
        let r = try rig(); try r.src.save(state()); _ = try migrator(r).run()
        let name = Data(DemoSeed.make().cards[0].name.utf8)
        for bytes in try TestSupport.allBytes(r.rs.files) { XCTAssertNil(bytes.range(of: name)) }
    }
}

@MainActor
final class AppStoreFailSafeTests: XCTestCase {
    func fileRepo() throws -> (FileRepository, ProtectedFileStore) {
        let s = TestSupport.tempStore(self); try s.prepare()
        var r = FileRepository(); r.store = s; r.fileName = "monlume-state.json"; r.legacyFileName = nil
        return (r, s)
    }

    func testCorruptFileIsNotOverwrittenByAnyMutation() throws {
        let (repo, store) = try fileRepo()
        let garbage = Data("{broken".utf8)
        try store.write(garbage, name: "monlume-state.json")
        let app = AppStore(repo: repo)
        XCTAssertEqual(app.storeFailure?.kind, .corrupt)
        app.updateCash(Money.rupees(5)); app.startDemo(); app.save()
        XCTAssertEqual(try store.read("monlume-state.json"), garbage)
    }

    func testStartFreshKeepsUnreadableFileAside() throws {
        let (repo, store) = try fileRepo()
        let garbage = Data("{broken".utf8)
        try store.write(garbage, name: "monlume-state.json")
        let app = AppStore(repo: repo)
        XCTAssertNotNil(app.startFreshKeepingUnreadable())
        XCTAssertNil(app.storeFailure)
        let kept = try store.list().filter { $0.contains("unreadable") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try store.read(kept[0]), garbage)
    }

    func testRetryLoadRecoversAfterTransientFailure() throws {
        final class Flaky: FinanceRepository {
            var fail = true; let state: PersistedState
            init(_ s: PersistedState) { state = s }
            func load() -> LoadOutcome { fail ? .failed(StoreFailure(kind: .unreadable, detail: "x")) : .loaded(state) }
            func save(_ s: PersistedState) throws {}
            func setAsideUnreadable() throws -> String { "" }
            func wipe() throws {}
        }
        let flaky = Flaky(PersistedState(hasOnboarded: true, isDemo: true, data: DemoSeed.make(), prefs: Preferences()))
        let app = AppStore(repo: flaky)
        XCTAssertNotNil(app.storeFailure); XCTAssertTrue(app.data.cards.isEmpty)
        flaky.fail = false
        XCTAssertTrue(app.retryLoad())
        XCTAssertNil(app.storeFailure); XCTAssertFalse(app.data.cards.isEmpty)
    }

    func testSaveErrorIsReportedNotSwallowed() throws {
        struct Failing: FinanceRepository {
            func load() -> LoadOutcome { .empty }
            func save(_ s: PersistedState) throws { throw RecordStoreError.io }
            func setAsideUnreadable() throws -> String { "" }
            func wipe() throws {}
        }
        let app = AppStore(repo: Failing())
        app.startDemo()
        XCTAssertNotNil(app.saveError)
    }

    func testClearForLockDropsDataAndBlocksSave() throws {
        let app = AppStore(repo: MemoryRepository())
        app.startDemo()
        app.clearForLock(StoreFailure(kind: .locked, detail: ""))
        XCTAssertTrue(app.data.cards.isEmpty)
        XCTAssertEqual(app.storeFailure?.kind, .locked)
    }

    func testHideBalancesMasksDisplay() throws {
        let app = AppStore(repo: MemoryRepository())
        app.startDemo(); app.setPrefs(Preferences(appearance: .system, hideBalances: true))
        XCTAssertEqual(app.display(Money.rupees(1234)), AppStore.mask)
    }
}

final class MoneyParsingTests: XCTestCase {
    func testParseAccepts() {
        XCTAssertEqual(Money.parse("1234.56"), Money(paise: 123_456))
        XCTAssertEqual(Money.parse("₹ 1,23,456"), Money(paise: 12_345_600))
        XCTAssertEqual(Money.parse("-5.5"), Money(paise: -550))
        XCTAssertEqual(Money.parse("0.1"), Money(paise: 10))                    // exact, no float error
    }
    func testParseRejects() {
        for bad in ["", "abc", "1.234", "1e5", "--1", "1.2.3", "12abc", ".5", "5.", "NaN", "inf", "1000000000000.01"] {
            XCTAssertNil(Money.parse(bad), bad)
        }
    }
    func testFromDoubleNeverTraps() {
        XCTAssertEqual(Money.fromDouble(.nan), .zero)
        XCTAssertEqual(Money.fromDouble(.infinity), .zero)
        XCTAssertEqual(Money.fromDouble(-.infinity), .zero)
        XCTAssertEqual(Money.fromDouble(1e300), Money.maxInput)
        XCTAssertEqual(Money.fromDouble(-1e300), Money(paise: -Money.maxInputPaise))
        XCTAssertEqual(Money.fromDouble(12.34), Money(paise: 1234))
    }
    func testCheckedArithmetic() {
        XCTAssertNil(Money(paise: .max).adding(Money(paise: 1)))
        XCTAssertNil(Money(paise: .min).subtracting(Money(paise: 1)))
        XCTAssertEqual(Money(paise: 5).adding(Money(paise: 7)), Money(paise: 12))
    }
}
