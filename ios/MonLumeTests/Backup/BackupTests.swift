import XCTest
@testable import MonLume

final class BackupTests: XCTestCase {
    private let secret = "correct horse battery"
    private let rounds: UInt32 = 100_000            // the lowest a file may use; keeps the suite quick

    /// Real imports, so the backup holds what cloud sync leaves out.
    private func populated() async throws -> FinanceData {
        var d = FinanceData.empty; d.asOf = Date(timeIntervalSince1970: 1_798_700_000)
        for (i, pdf) in [StatementFixtures.pdf(StatementFixtures.icici), StatementFixtures.pdf(StatementFixtures.bank)].enumerated() {
            let doc = try await ManualImportProvider().fetch(.file(pdf, password: nil)).first!
            switch doc.document {
            case .card(let c): try ImportPlanner.apply(ImportPlanner.plan(card: c, target: .new(name: "A"), source: doc.source, data: d), newCardName: "Card \(i)", updateBalance: true, source: doc.source, to: &d)
            case .bank(let b): try ImportPlanner.apply(ImportPlanner.plan(bank: b, target: .new(institution: "", name: ""), source: doc.source, data: d), newAccount: ("Example", "Savings"), cashIncludesAccount: false, source: doc.source, to: &d)
            }
        }
        return d
    }
    private func seal(_ d: FinanceData) throws -> Data { try BackupArchive.seal(data: d, prefs: Preferences(), passphrase: secret, iterations: rounds) }

    func testRoundTripKeepsTheRecordsCloudSyncNeverSends() async throws {
        let d = try await populated()
        XCTAssertFalse(d.bankTransactions.isEmpty); XCTAssertEqual(d.imports.count, 2); XCTAssertFalse(d.origins.isEmpty)
        XCTAssertEqual(try BackupArchive.open(seal(d), passphrase: secret).data, d)
    }

    func testFileShowsNothingAndDiffersEveryTime() async throws {
        let d = try await populated(), a = try seal(d), b = try seal(d)
        XCTAssertNotEqual(a.dropFirst(8), b.dropFirst(8))
        for word in ["GROCERS", "4821", "Savings", "cards", secret] { XCTAssertNil(a.range(of: Data(word.utf8)), word) }
    }

    func testWrongPassphraseAndEveryKindOfDamageAreRefused() throws {
        let f = try seal(.empty)
        XCTAssertThrowsError(try BackupArchive.open(f, passphrase: "wrong horse battery")) { XCTAssertEqual($0 as? BackupCrypto.Failure, .wrongPassphraseOrDamaged) }
        for i in [10, 26, 40, f.count - 1] {          // salt, nonce, contents, tag
            var x = f; x[i] ^= 1
            XCTAssertThrowsError(try BackupArchive.open(x, passphrase: secret), "byte \(i)") { XCTAssertEqual($0 as? BackupCrypto.Failure, .wrongPassphraseOrDamaged) }
        }
        XCTAssertThrowsError(try BackupArchive.open(f.dropLast(5), passphrase: secret))
        XCTAssertThrowsError(try BackupArchive.open(Data("%PDF-1.7 not a backup at all, just a document".utf8) + Data(count: 60), passphrase: secret)) { XCTAssertEqual($0 as? BackupCrypto.Failure, .notABackup) }
        var newer = f; newer[3] = UInt8(ascii: "2")
        XCTAssertThrowsError(try BackupArchive.open(newer, passphrase: secret)) { XCTAssertEqual($0 as? BackupCrypto.Failure, .newerVersion) }
    }

    func testAFileCannotChooseAWeakOrEndlessKeyDerivation() throws {
        for bytes: [UInt8] in [[0, 0, 0, 1], [0xff, 0xff, 0xff, 0xff]] {
            var f = try seal(.empty); f.replaceSubrange(4..<8, with: bytes)
            XCTAssertThrowsError(try BackupArchive.open(f, passphrase: secret)) { XCTAssertEqual($0 as? BackupCrypto.Failure, .notABackup) }
        }
        XCTAssertGreaterThanOrEqual(BackupCrypto.iterations, 600_000)
    }

    func testPassphraseRules() throws {
        XCTAssertThrowsError(try BackupCrypto.seal(Data([1]), passphrase: "elevenchars", iterations: rounds)) { XCTAssertEqual($0 as? BackupCrypto.Failure, .weakPassphrase) }
        // "é" typed as one character or as two is the same passphrase.
        XCTAssertEqual(try BackupCrypto.open(BackupCrypto.seal(Data([7]), passphrase: "caf\u{e9} monsoon 9", iterations: rounds), passphrase: "cafe\u{301} monsoon 9"), Data([7]))
        let s = BackupCrypto.suggestedPassphrase()
        XCTAssertEqual(s.count, 29); XCTAssertNotEqual(s, BackupCrypto.suggestedPassphrase())
    }

    func testInconsistentContentsAreRefused() throws {
        var d = FinanceData.empty
        d.balances = [AccountBalance(id: "b", accountID: "gone", asOf: Date(), amount: .rupees(1), provenance: .manual, sourceID: "")]
        let f = try BackupCrypto.seal(JSONEncoder().encode(BackupArchive(createdAt: Date(), data: d, prefs: Preferences())), passphrase: secret, iterations: rounds)
        XCTAssertThrowsError(try BackupArchive.open(f, passphrase: secret)) { XCTAssertEqual($0 as? BackupArchive.Failure, .inconsistent) }
    }

    func testRestoreReplacesAndUnlinksSyncOrChangesNothing() async throws {
        let archive = BackupArchive(createdAt: Date(), data: try await populated(), prefs: Preferences())
        let (s, repo) = MemoryRepository.store()
        s.data.cash = .rupees(42); s.sync = SyncMetadata(); s.save()
        repo.fails = true
        XCTAssertThrowsError(try s.restore(archive)); XCTAssertEqual(s.data.cash, .rupees(42)); XCTAssertNotNil(s.sync)
        repo.fails = false
        try s.restore(archive)
        XCTAssertEqual(s.data, archive.data); XCTAssertNil(s.sync); XCTAssertEqual(repo.saved?.data, archive.data)
        let (plain, _) = MemoryRepository.store(encrypted: false)
        XCTAssertThrowsError(try plain.restore(archive)) { XCTAssertEqual($0 as? ImportStoreError, .needsVault) }
    }

    /// The point of a backup: a second vault with its own key, as on a new phone, ends up with the same records on disk.
    func testRestoreIntoANewVault() async throws {
        let d = try await populated(), file = try seal(d)
        let files = TestSupport.tempStore(self), (ring, _) = TestSupport.keyring()
        func repo() -> EncryptedFinanceRepository { EncryptedFinanceRepository(store: EncryptedRecordStore(files: files, vaultID: "new-phone", keyring: ring), keyring: ring) }
        let s = AppStore(repo: repo()); s.hasOnboarded = true
        try s.restore(BackupArchive.open(file, passphrase: secret))
        guard case .loaded(let again) = repo().load() else { return XCTFail("not readable") }
        func ids(_ x: FinanceData) -> [Set<String>] { [Set(x.cards.map(\.id)), Set(x.entries.map(\.id)), Set(x.statements.map(\.id)), Set(x.bankTransactions.map(\.id)), Set(x.imports.map(\.id)), Set(x.balances.map(\.id))] }
        XCTAssertEqual(ids(again.data), ids(d)); XCTAssertEqual(again.data.origins, d.origins)
    }
}
