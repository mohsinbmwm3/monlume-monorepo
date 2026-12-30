import XCTest
import CryptoKit
@testable import MonLume

final class EncryptedRecordStoreTests: XCTestCase {
    func recs(_ n: Int = 5, tag: String = "") -> [RecordPayload] {
        (0..<n).map { RecordPayload(kind: "card", id: "c\($0)", data: Data("\(TestSupport.marker) card \($0) \(tag)".utf8)) }
    }
    func setUpStore() -> (EncryptedRecordStore, ProtectedFileStore, VaultKeyring) {
        let files = TestSupport.tempStore(self)
        try? files.prepare()
        let (ring, _) = TestSupport.keyring()
        return (TestSupport.recordStore(self, ring: ring, files: files), files, ring)
    }
    func reopen(_ files: ProtectedFileStore, _ ring: VaultKeyring) -> EncryptedRecordStore {
        TestSupport.recordStore(self, ring: ring, files: files)
    }

    func testEmptyStoreLoadsEmptyAndHasNoData() throws {
        let (s, _, _) = setUpStore()
        XCTAssertFalse(s.hasData)
        XCTAssertEqual(try s.loadAll(), [])
    }

    func testRoundTripAcrossInstances() throws {
        let (s, files, ring) = setUpStore()
        try s.commit(recs())
        XCTAssertTrue(s.hasData)
        let loaded = try reopen(files, ring).loadAll()
        XCTAssertEqual(Set(loaded.map(\.id)), Set(recs().map(\.id)))
        XCTAssertEqual(loaded.first { $0.id == "c3" }?.data, recs()[3].data)
    }

    func testNoPlaintextOrRecordNamesOnDisk() throws {
        let (s, files, _) = setUpStore()
        try s.commit(recs())
        for name in try files.list() {
            XCTAssertTrue(name.hasSuffix(".mlrec"))
            XCTAssertFalse(name.contains("c1"))                                // file names are hashed
        }
        for bytes in try TestSupport.allBytes(files) {
            XCTAssertNil(bytes.range(of: Data(TestSupport.marker.utf8)))
        }
    }

    func testUnchangedRecordsAreNotRewritten() throws {
        let (s, files, _) = setUpStore()
        try s.commit(recs())
        let before = Set(try files.list().filter { $0 != EncryptedRecordStore.manifestName })
        var next = recs(); next[2].data = Data("changed".utf8)
        try s.commit(next)
        let after = Set(try files.list().filter { $0 != EncryptedRecordStore.manifestName })
        XCTAssertEqual(before.intersection(after).count, 4)                    // four untouched files kept
        XCTAssertEqual(after.subtracting(before).count, 1)                     // one new revision
        XCTAssertEqual(before.subtracting(after).count, 1)                     // superseded revision removed
    }

    func testDeletedRecordDisappears() throws {
        let (s, files, ring) = setUpStore()
        try s.commit(recs())
        try s.commit(Array(recs().dropLast()))
        XCTAssertEqual(try reopen(files, ring).loadAll().count, 4)
    }

    func testTamperedRecordFailsClosed() throws {
        let (s, files, ring) = setUpStore()
        try s.commit(recs())
        let victim = try files.list().first { $0 != EncryptedRecordStore.manifestName }!
        var b = try files.read(victim)!; b[b.count - 5] ^= 0x01
        try files.write(b, name: victim)
        XCTAssertThrowsError(try reopen(files, ring).loadAll()) { XCTAssertEqual($0 as? RecordStoreError, .corrupt) }
    }

    func testSwappedRecordFilesFailClosed() throws {
        let (s, files, ring) = setUpStore()
        try s.commit(recs(2))
        let names = try files.list().filter { $0 != EncryptedRecordStore.manifestName }
        let a = try files.read(names[0])!, b = try files.read(names[1])!
        try files.write(b, name: names[0]); try files.write(a, name: names[1])
        XCTAssertThrowsError(try reopen(files, ring).loadAll()) { XCTAssertEqual($0 as? RecordStoreError, .corrupt) }
    }

    func testMissingRecordFileFailsClosed() throws {
        let (s, files, ring) = setUpStore()
        try s.commit(recs())
        try files.remove(try files.list().first { $0 != EncryptedRecordStore.manifestName }!)
        XCTAssertThrowsError(try reopen(files, ring).loadAll()) { XCTAssertEqual($0 as? RecordStoreError, .corrupt) }
    }

    func testDeletedManifestIsCorruptionNotEmpty() throws {
        let (s, files, ring) = setUpStore()
        try s.commit(recs())
        try files.remove(EncryptedRecordStore.manifestName)
        let r = reopen(files, ring)
        XCTAssertTrue(r.hasData)
        XCTAssertThrowsError(try r.loadAll()) { XCTAssertEqual($0 as? RecordStoreError, .corrupt) }
    }

    func testRollbackToOlderRecordFileIsDetected() throws {
        let (s, files, ring) = setUpStore()
        try s.commit(recs(1))
        let oldName = try files.list().first { $0 != EncryptedRecordStore.manifestName }!
        let oldBytes = try files.read(oldName)!
        var v2 = recs(1); v2[0].data = Data("v2".utf8)
        try s.commit(v2)
        let newName = try files.list().first { $0 != EncryptedRecordStore.manifestName }!
        try files.write(oldBytes, name: newName)                                // old ciphertext under the new slot
        XCTAssertThrowsError(try reopen(files, ring).loadAll()) { XCTAssertEqual($0 as? RecordStoreError, .corrupt) }
    }

    func testWrongKeyFailsAndDoesNotModifyFiles() throws {
        let (s, files, _) = setUpStore()
        try s.commit(recs())
        let snapshot = try TestSupport.allBytes(files)
        let (otherRing, _) = TestSupport.keyring()
        let other = TestSupport.recordStore(self, ring: otherRing, files: files)
        XCTAssertThrowsError(try other.loadAll()) { XCTAssertEqual($0 as? RecordStoreError, .corrupt) }
        XCTAssertThrowsError(try other.commit(recs()))
        XCTAssertEqual(Set(try TestSupport.allBytes(files)), Set(snapshot))
    }

    func testLockedStoreRefusesReadAndWrite() throws {
        let (s, _, ring) = setUpStore()
        try s.commit(recs())
        ring.clear()
        XCTAssertThrowsError(try s.loadAll()) { XCTAssertEqual($0 as? RecordStoreError, .locked) }
        XCTAssertThrowsError(try s.commit(recs())) { XCTAssertEqual($0 as? RecordStoreError, .locked) }
    }

    // MARK: Crash simulation

    func testCrashAfterSomeRecordWritesKeepsPreviousState() throws {
        let (s, files, ring) = setUpStore()
        try s.commit(recs(4, tag: "A"))
        s.failAfterRecordWrites = 2
        XCTAssertThrowsError(try s.commit(recs(4, tag: "B")))
        let loaded = try reopen(files, ring).loadAll()
        XCTAssertEqual(loaded.count, 4)
        XCTAssertTrue(loaded.allSatisfy { String(decoding: $0.data, as: UTF8.self).hasSuffix("A") })
    }

    func testCrashBeforeManifestKeepsPreviousStateAndNextCommitRecovers() throws {
        let (s, files, ring) = setUpStore()
        try s.commit(recs(3, tag: "A"))
        s.failBeforeManifest = true
        XCTAssertThrowsError(try s.commit(recs(3, tag: "B")))
        XCTAssertTrue(try reopen(files, ring).loadAll().allSatisfy { String(decoding: $0.data, as: UTF8.self).hasSuffix("A") })
        let fresh = reopen(files, ring)
        try fresh.commit(recs(3, tag: "C"))
        XCTAssertTrue(try reopen(files, ring).loadAll().allSatisfy { String(decoding: $0.data, as: UTF8.self).hasSuffix("C") })
        XCTAssertEqual(try files.list().count, 4)                              // 3 records + manifest, orphans cleaned
    }

    func testCrashDuringVeryFirstCommitLeavesStoreUsable() throws {
        let (s, files, ring) = setUpStore()
        s.failBeforeManifest = true
        XCTAssertThrowsError(try s.commit(recs(2)))
        // Records exist without a manifest: reported as corrupt, never silently treated as empty or overwritten.
        XCTAssertThrowsError(try reopen(files, ring).loadAll()) { XCTAssertEqual($0 as? RecordStoreError, .corrupt) }
    }

    // MARK: Key rotation

    func testRotationReencryptsInResumableBatches() throws {
        let files = TestSupport.tempStore(self); try files.prepare()
        let (ring1, keys1) = TestSupport.keyring()
        let s1 = TestSupport.recordStore(self, ring: ring1, files: files)
        try s1.commit(recs(5))
        XCTAssertEqual(try s1.keyVersionsInUse(), [1])

        let k2 = SymmetricKey(size: .bits256)
        let ring2 = VaultKeyring(); ring2.install(keys: [1: keys1[1]!, 2: k2], current: 2)
        let s2 = reopen(files, ring2)
        XCTAssertEqual(try s2.loadAll().count, 5)                              // old records still readable
        XCTAssertEqual(try s2.reencryptOldKeys(limit: 2), 3)
        XCTAssertEqual(try s2.keyVersionsInUse(), [1, 2])
        XCTAssertEqual(try reopen(files, ring2).reencryptOldKeys(limit: 10), 0)  // resumes in a new instance
        XCTAssertEqual(try reopen(files, ring2).keyVersionsInUse(), [2])

        let ringOnly2 = VaultKeyring(); ringOnly2.install(keys: [2: k2], current: 2)   // old key retired
        XCTAssertEqual(try reopen(files, ringOnly2).loadAll().count, 5)
    }

    func testMissingOldKeyReportsKeyUnavailable() throws {
        let files = TestSupport.tempStore(self); try files.prepare()
        let (ring1, _) = TestSupport.keyring()
        try TestSupport.recordStore(self, ring: ring1, files: files).commit(recs(1))
        let ring2 = VaultKeyring(); ring2.install(keys: [2: SymmetricKey(size: .bits256)], current: 2)
        XCTAssertThrowsError(try reopen(files, ring2).loadAll()) { XCTAssertEqual($0 as? RecordStoreError, .keyUnavailable(1)) }
    }

    func testFilesAreExcludedFromBackup() throws {
        let (s, files, _) = setUpStore()
        try s.commit(recs(1))
        let v = try files.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(v.isExcludedFromBackup, true)
    }
}
