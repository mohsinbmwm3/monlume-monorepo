import XCTest
import CryptoKit
@testable import MonLume

enum TestSupport {
    /// A fresh temporary directory, removed by the caller's `addTeardownBlock`.
    static func tempStore(_ test: XCTestCase) -> ProtectedFileStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("monlume-tests-\(UUID().uuidString)", isDirectory: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return ProtectedFileStore(directory: dir)
    }

    static func keyring(versions: [UInt32] = [1]) -> (VaultKeyring, [UInt32: SymmetricKey]) {
        var keys: [UInt32: SymmetricKey] = [:]
        for v in versions { keys[v] = SymmetricKey(size: .bits256) }
        let ring = VaultKeyring()
        ring.install(keys: keys, current: versions.max()!)
        return (ring, keys)
    }

    static func recordStore(_ test: XCTestCase, ring: VaultKeyring, vaultID: String = "test-vault", files: ProtectedFileStore? = nil) -> EncryptedRecordStore {
        EncryptedRecordStore(files: files ?? tempStore(test), vaultID: vaultID, keyring: ring)
    }

    /// Every byte of every file in the store, for plaintext-leak audits.
    static func allBytes(_ files: ProtectedFileStore) throws -> [Data] {
        try files.list().compactMap { try files.read($0) }
    }

    static func hex(_ s: String) -> Data {
        var d = Data(); var i = s.startIndex
        while i < s.endIndex { let j = s.index(i, offsetBy: 2); d.append(UInt8(s[i..<j], radix: 16)!); i = j }
        return d
    }

    static let marker = "MONLUME-SYNTHETIC-MARKER-7f3a"
}
