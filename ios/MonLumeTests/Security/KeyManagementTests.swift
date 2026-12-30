import XCTest
import CryptoKit
@testable import MonLume

final class KeyManagementTests: XCTestCase {
    let vault = "v1"
    func manager(_ kc: InMemoryKeychain) -> VaultKeyManager { VaultKeyManager(keychain: kc) }
    func keyBytes(_ k: SymmetricKey) -> Data { k.withUnsafeBytes { Data($0) } }

    func testCreateAndLoadKey() throws {
        let kc = InMemoryKeychain(), m = manager(kc)
        let created = try m.createVault(vaultID: vault, storeIsEmpty: true)
        XCTAssertEqual(created.bitCount, 256)
        XCTAssertEqual(try m.currentVersion(vaultID: vault), 1)
        XCTAssertEqual(keyBytes(try m.loadKey(vaultID: vault, version: 1, context: nil)), keyBytes(created))
        XCTAssertEqual(kc.accounts.count, 2)                                   // one key item + one metadata item
    }

    func testIndependentKeysPerVault() throws {
        let kc = InMemoryKeychain(), m = manager(kc)
        let a = try m.createVault(vaultID: "A", storeIsEmpty: true), b = try m.createVault(vaultID: "B", storeIsEmpty: true)
        XCTAssertNotEqual(keyBytes(a), keyBytes(b))
    }

    func testCreateNeverOverwritesExistingKey() throws {
        let kc = InMemoryKeychain(), m = manager(kc)
        let first = try m.createVault(vaultID: vault, storeIsEmpty: true)
        XCTAssertThrowsError(try m.createVault(vaultID: vault, storeIsEmpty: true)) { XCTAssertEqual($0 as? VaultKeyError, .alreadyExists) }
        XCTAssertThrowsError(try m.createVault(vaultID: vault, storeIsEmpty: false)) { XCTAssertEqual($0 as? VaultKeyError, .alreadyExists) }
        XCTAssertEqual(keyBytes(try m.loadKey(vaultID: vault, version: 1, context: nil)), keyBytes(first))
    }

    func testKeychainFailureDuringCreateLeavesNothingBehindThatLooksValid() throws {
        let kc = InMemoryKeychain(), m = manager(kc)
        kc.failNextAdd = .interactionNotAllowed
        XCTAssertThrowsError(try m.createVault(vaultID: vault, storeIsEmpty: true))
        XCTAssertFalse(try m.hasVault(vaultID: vault))
    }

    func testOrphanKeyIsReplacedOnlyWhenStoreIsEmpty() throws {
        let kc = InMemoryKeychain(), m = manager(kc)
        try kc.add(Data(count: 32), account: VaultKeyManager.keyAccount(vault, 1), protection: .deviceOnly)   // key, no metadata
        XCTAssertThrowsError(try m.createVault(vaultID: vault, storeIsEmpty: false)) { XCTAssertEqual($0 as? VaultKeyError, .inconsistent) }
        XCTAssertNoThrow(try m.createVault(vaultID: vault, storeIsEmpty: true))
    }

    func testReadFailuresAreDistinctAndNeverNotFound() throws {
        let kc = InMemoryKeychain(), m = manager(kc)
        _ = try m.createVault(vaultID: vault, storeIsEmpty: true)
        for e in [KeychainError.interactionNotAllowed, .authFailed, .userCancelled, .unhandled(-1)] {
            kc.failNextRead = e
            XCTAssertThrowsError(try m.loadKey(vaultID: vault, version: 1, context: nil)) { XCTAssertEqual($0 as? VaultKeyError, .keychain(e)) }
        }
        let before = kc.accounts
        _ = try? m.loadKey(vaultID: vault, version: 1, context: nil)
        XCTAssertEqual(kc.accounts, before)                                     // reads never create or remove items
    }

    func testMissingKeyReportsKeyMissing() throws {
        let kc = InMemoryKeychain(), m = manager(kc)
        _ = try m.createVault(vaultID: vault, storeIsEmpty: true)
        try kc.delete(account: VaultKeyManager.keyAccount(vault, 1))
        XCTAssertThrowsError(try m.loadKey(vaultID: vault, version: 1, context: nil)) { XCTAssertEqual($0 as? VaultKeyError, .keyMissing(version: 1)) }
    }

    func testRotationAddsVersionAndKeepsOldUntilRetired() throws {
        let kc = InMemoryKeychain(), m = manager(kc)
        let k1 = try m.createVault(vaultID: vault, storeIsEmpty: true)
        let (v2, k2) = try m.beginRotation(vaultID: vault)
        XCTAssertEqual(v2, 2); XCTAssertEqual(try m.currentVersion(vaultID: vault), 2)
        XCTAssertNotEqual(keyBytes(k1), keyBytes(k2))
        XCTAssertEqual(keyBytes(try m.loadKey(vaultID: vault, version: 1, context: nil)), keyBytes(k1))   // old key still there
        XCTAssertThrowsError(try m.retire(vaultID: vault, version: 2)) { XCTAssertEqual($0 as? VaultKeyError, .inconsistent) }   // not the current key
        try m.retire(vaultID: vault, version: 1)
        XCTAssertThrowsError(try m.loadKey(vaultID: vault, version: 1, context: nil))
    }

    func testNoVaultIsNotFoundNotCreated() throws {
        let kc = InMemoryKeychain(), m = manager(kc)
        XCTAssertThrowsError(try m.currentVersion(vaultID: vault)) { XCTAssertEqual($0 as? VaultKeyError, .vaultNotFound) }
        XCTAssertTrue(kc.accounts.isEmpty)
    }
}

final class VaultSessionTests: XCTestCase {
    let vault = "v1"
    func session(_ kc: InMemoryKeychain, auth: FakeDeviceAuthentication = FakeDeviceAuthentication()) -> VaultSession {
        VaultSession(vaultID: vault, keys: VaultKeyManager(keychain: kc), auth: auth)
    }

    func testCreateUnlockLockCycle() async {
        let kc = InMemoryKeychain(), s = session(kc)
        var state = await s.refresh(); XCTAssertEqual(state, .noVault)
        state = await s.createVault(storeIsEmpty: true, reason: "test"); XCTAssertEqual(state, .unlocked)
        XCTAssertTrue(s.keyring.isUnlocked)
        let e1 = s.keyring.epoch
        await s.lock()
        XCTAssertFalse(s.keyring.isUnlocked); XCTAssertNil(s.keyring.current)
        XCTAssertGreaterThan(s.keyring.epoch, e1)                              // stale async results can detect the change
        state = await s.unlock(reason: "test", hasEncryptedData: true); XCTAssertEqual(state, .unlocked)
        XCTAssertTrue(s.keyring.isUnlocked)
    }

    func testCancelledOrFailedAuthKeepsLocked() async {
        let kc = InMemoryKeychain()
        _ = await session(kc).createVault(storeIsEmpty: true, reason: "t")
        for r in [DeviceAuthError.cancelled, .failed] {
            let s = session(kc, auth: FakeDeviceAuthentication(passcodeSet: true, result: .failure(r)))
            let st = await s.unlock(reason: "t", hasEncryptedData: true)
            XCTAssertEqual(st, .locked); XCTAssertFalse(s.keyring.isUnlocked)
        }
    }

    func testNoPasscodeBlocksSetupAndUnlock() async {
        let kc = InMemoryKeychain()
        let s = session(kc, auth: FakeDeviceAuthentication(passcodeSet: false))
        let a = await s.createVault(storeIsEmpty: true, reason: "t")
        guard case .unavailable = a else { return XCTFail("expected unavailable, got \(a)") }
        XCTAssertTrue(kc.accounts.isEmpty)
        let b = await s.unlock(reason: "t", hasEncryptedData: false)
        guard case .unavailable = b else { return XCTFail("expected unavailable, got \(b)") }
    }

    func testKeychainLockedDeviceIsUnavailableNotReset() async {
        let kc = InMemoryKeychain(), s = session(kc)
        _ = await s.createVault(storeIsEmpty: true, reason: "t"); await s.lock()
        let before = kc.accounts
        kc.failNextRead = .interactionNotAllowed
        let st = await s.unlock(reason: "t", hasEncryptedData: true)
        guard case .unavailable = st else { return XCTFail("expected unavailable, got \(st)") }
        XCTAssertEqual(kc.accounts, before)
    }

    func testMissingKeyWithExistingDataNeverGeneratesANewOne() async {
        let kc = InMemoryKeychain(), s = session(kc)
        _ = await s.createVault(storeIsEmpty: true, reason: "t"); await s.lock()
        try? kc.delete(account: VaultKeyManager.keyAccount(vault, 1))
        let st = await s.unlock(reason: "t", hasEncryptedData: true)
        XCTAssertEqual(st, .keyMissing)
        XCTAssertFalse(try kc.exists(account: VaultKeyManager.keyAccount(vault, 1)))      // still absent
        XCTAssertFalse(s.keyring.isUnlocked)
    }

    func testMissingMetadataWithDataIsKeyMissingAndWithoutDataIsNoVault() async {
        let kc = InMemoryKeychain(), s = session(kc)
        var st = await s.unlock(reason: "t", hasEncryptedData: true); XCTAssertEqual(st, .keyMissing)
        st = await s.unlock(reason: "t", hasEncryptedData: false); XCTAssertEqual(st, .noVault)
        XCTAssertTrue(kc.accounts.isEmpty)
    }
}
