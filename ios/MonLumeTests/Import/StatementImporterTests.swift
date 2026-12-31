import XCTest
@testable import MonLume

@MainActor final class StatementImporterTests: XCTestCase {
    private final class Repo: FinanceRepository {
        var saved: PersistedState?, fails = false, encrypted = true
        var encryptsAtRest: Bool { encrypted }
        func load() -> LoadOutcome { saved.map { .loaded($0) } ?? .empty }
        func save(_ s: PersistedState) throws { if fails { throw CocoaError(.fileWriteOutOfSpace) }; saved = s }
        func setAsideUnreadable() throws -> String { "" }
        func wipe() throws { saved = nil }
    }
    private func make(encrypted: Bool = true, demo: Bool = false) -> (AppStore, StatementImporter, Repo) {
        let r = Repo(); r.encrypted = encrypted
        r.saved = PersistedState(hasOnboarded: true, isDemo: demo, data: demo ? DemoSeed.make() : .empty, prefs: Preferences())
        let s = AppStore(repo: r); return (s, StatementImporter(store: s), r)
    }
    private func inbox(_ d: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/Inbox"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent("s.pdf"); try d.write(to: u); return u
    }

    func testPasswordThenPreviewThenSave() async throws {
        let (store, i, repo) = make(); let start = store.data
        await i.receive(try inbox(StatementFixtures.pdf(StatementFixtures.icici, password: "synthetic-1")), unlocked: true)
        XCTAssertEqual(i.phase, .password(wrong: false)); await i.submit(password: "x"); XCTAssertEqual(i.phase, .password(wrong: true))
        await i.submit(password: "synthetic-1"); XCTAssertEqual(i.phase, .preview); XCTAssertTrue(i.canSave)
        XCTAssertTrue(store.data.cards.isEmpty)                       // nothing is stored before the user confirms
        i.save(); guard case .done = i.phase else { return XCTFail() }
        XCTAssertEqual(store.data.cards[0].remainingBilled, .rupees(8_618)); XCTAssertEqual(store.origin(card: store.data.cards[0]).kind, .imported)
        let bytes = String(decoding: try JSONEncoder().encode(XCTUnwrap(repo.saved)), as: UTF8.self)
        XCTAssertFalse(bytes.contains("synthetic-1")); XCTAssertFalse(bytes.contains("s.pdf"))
        i.isPresented = false
        await i.receive(try inbox(StatementFixtures.pdf(StatementFixtures.icici)), unlocked: true)      // same statement, different bytes
        i.cardTarget = .existing(store.data.cards[0].id); XCTAssertFalse(i.canSave)
        try store.undoImport(store.data.imports[0].id); XCTAssertEqual(store.data, start)
    }
    func testASharedFileWaitsForUnlockAndItsInboxCopyIsDeleted() async throws {
        let (_, i, _) = make(); let u = try inbox(StatementFixtures.pdf(StatementFixtures.rbl))
        await i.receive(u, unlocked: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: u.path)); XCTAssertTrue(i.hasPending); XCTAssertFalse(i.isPresented)
        await i.resumePending(); XCTAssertEqual(i.phase, .preview); XCTAssertTrue(i.isPresented)
        i.discard(); XCTAssertEqual(i.phase, .idle); XCTAssertNil(i.card); XCTAssertFalse(i.isPresented)
    }
    func testRefusedWithoutAVaultOrOverDemoData() async throws {
        for (s, i, _) in [make(encrypted: false), make(demo: true)] {
            let before = s.data; await i.load(.success(StatementFixtures.pdf(StatementFixtures.rbl)))
            guard case .failed = i.phase else { XCTFail(); continue }
            XCTAssertThrowsError(try s.commit { $0.cash = .zero }); XCTAssertEqual(s.data, before)
        }
    }
    func testAFailedSaveChangesNothing() async throws {
        let (store, i, repo) = make(); let start = store.data; await i.load(.success(StatementFixtures.pdf(StatementFixtures.rbl))); repo.fails = true
        i.save(); XCTAssertEqual(store.data, start); XCTAssertEqual(i.phase, .preview); XCTAssertNotNil(i.saveError)
        repo.fails = false; i.save(); XCTAssertEqual(store.data.cards.count, 1)
    }
    func testMismatchNeedsConsentAndCashNeedsAnAnswer() async throws {
        let (store, i, _) = make(); store.updateCash(.rupees(200_000))
        await i.load(.success(StatementFixtures.pdf(StatementFixtures.rbl.replacingOccurrences(of: "1,590.00", with: "1,600.00"))))
        XCTAssertFalse(i.canSave); i.acceptsProblems = true; XCTAssertTrue(i.canSave); i.discard()
        await i.load(.success(StatementFixtures.pdf(StatementFixtures.bank)))
        XCTAssertTrue(i.needsCashAnswer); XCTAssertFalse(i.canSave); i.cashIncludesAccount = true; i.save()
        XCTAssertEqual(store.data.totalCash, .rupees(200_000)); XCTAssertEqual(store.data.cash, .rupees(85_000))
    }
    func testAnOldStatementDoesNotReplaceABalanceTypedLater() async throws {
        let (store, i, _) = make(); store.addCard(name: "Mine", limit: nil, billed: .rupees(3_000)); let id = store.data.cards[0].id
        let old = StatementFixtures.rbl.replacingOccurrences(of: "2026", with: "2025")
        await i.load(.success(StatementFixtures.pdf(old))); i.cardTarget = .existing(id)
        XCTAssertFalse(i.updateBalance); i.save()
        XCTAssertEqual(store.data.cards[0].remainingBilled, .rupees(3_000)); XCTAssertEqual(store.data.statements.count, 1); XCTAssertEqual(store.origin(card: store.data.cards[0]).kind, .manual)
        try store.undoImport(store.data.imports[0].id); i.discard()
        await i.load(.success(StatementFixtures.pdf(old))); i.cardTarget = .existing(id); i.updateBalance = true; i.save()
        XCTAssertEqual(store.data.cards[0].remainingBilled, .rupees(1_590))
    }
    func testManualChangesAreLabelled() {
        let (store, _, _) = make(); store.addCard(name: "A", limit: nil, billed: .rupees(500)); store.updateCash(.rupees(900)); let c = store.data.cards[0]
        XCTAssertEqual(store.origin(card: c).kind, .manual); XCTAssertEqual(store.cashOrigin.kind, .manual)
        XCTAssertTrue(store.recordPayment(.rupees(100), cardID: c.id)); XCTAssertEqual(store.origin(card: store.data.cards[0]).kind, .calculated); XCTAssertEqual(store.cashOrigin.kind, .calculated)
    }
}
