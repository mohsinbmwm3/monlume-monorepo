import XCTest
import CryptoKit
@testable import MonLume

final class VaultCryptoTests: XCTestCase {
    let crypto = AESGCMVaultCrypto()
    let vault = "vault-test"
    func header(_ rev: UInt64 = 1, kind: String = "card", id: String = "rec-1", keyVersion: UInt32 = 1) -> VaultRecordHeader {
        VaultRecordHeader(keyVersion: keyVersion, schemaVersion: 1, revision: rev, kind: kind, recordID: id)
    }
    let plain = Data(TestSupport.marker.utf8)

    func testRoundTrip() throws {
        let key = SymmetricKey(size: .bits256)
        let env = try crypto.seal(plain, header: header(), vaultID: vault, key: key)
        let out = try crypto.open(env, vaultID: vault, key: key)
        XCTAssertEqual(out.plaintext, plain)
        XCTAssertEqual(out.header, header())
    }

    func testSamePlaintextTwiceGivesDifferentOutput() throws {
        let key = SymmetricKey(size: .bits256)
        let a = try crypto.seal(plain, header: header(), vaultID: vault, key: key)
        let b = try crypto.seal(plain, header: header(), vaultID: vault, key: key)
        XCTAssertNotEqual(a, b)                               // fresh random nonce every time
        XCTAssertNotEqual(a.dropFirst(29).prefix(12), b.dropFirst(29).prefix(12))
    }

    func testEnvelopeContainsNoPlaintext() throws {
        let key = SymmetricKey(size: .bits256)
        let env = try crypto.seal(plain, header: header(), vaultID: vault, key: key)
        XCTAssertNil(env.range(of: plain))
    }

    func testWrongKeyFails() throws {
        let env = try crypto.seal(plain, header: header(), vaultID: vault, key: SymmetricKey(size: .bits256))
        XCTAssertThrowsError(try crypto.open(env, vaultID: vault, key: SymmetricKey(size: .bits256))) {
            XCTAssertEqual($0 as? VaultCryptoError, .authenticationFailed)
        }
    }

    func testEveryByteTamperIsRejected() throws {
        let key = SymmetricKey(size: .bits256)
        let env = try crypto.seal(plain, header: header(), vaultID: vault, key: key)
        for i in 0..<env.count {
            var bad = env
            bad[i] ^= 0x01
            XCTAssertThrowsError(try crypto.open(bad, vaultID: vault, key: key), "byte \(i) was accepted")
        }
    }

    func testTruncationAndExtensionRejected() throws {
        let key = SymmetricKey(size: .bits256)
        let env = try crypto.seal(plain, header: header(), vaultID: vault, key: key)
        for n in [0, 3, 10, env.count - 1, env.count - 16] {
            XCTAssertThrowsError(try crypto.open(env.prefix(n), vaultID: vault, key: key), "length \(n)")
        }
        XCTAssertThrowsError(try crypto.open(env + Data([0]), vaultID: vault, key: key))
    }

    func testWrongVaultIDFails() throws {
        let key = SymmetricKey(size: .bits256)
        let env = try crypto.seal(plain, header: header(), vaultID: "vault-A", key: key)
        XCTAssertThrowsError(try crypto.open(env, vaultID: "vault-B", key: key)) {
            XCTAssertEqual($0 as? VaultCryptoError, .authenticationFailed)        // account/vault mismatch
        }
    }

    func testRecordSubstitutionFails() throws {
        // Re-label record A's ciphertext as record B by rewriting only the header.
        let key = SymmetricKey(size: .bits256)
        let env = try crypto.seal(plain, header: header(id: "rec-A"), vaultID: vault, key: key)
        let oldLen = try AESGCMVaultCrypto.encodeHeader(header(id: "rec-A")).count
        let forged = try AESGCMVaultCrypto.encodeHeader(header(id: "rec-B")) + env.dropFirst(oldLen)
        XCTAssertThrowsError(try crypto.open(forged, vaultID: vault, key: key))
        // Same for kind, revision and key version.
        for h in [header(kind: "entry", id: "rec-A"), header(7, id: "rec-A"), header(id: "rec-A", keyVersion: 2)] {
            let f = try AESGCMVaultCrypto.encodeHeader(h) + env.dropFirst(oldLen)
            XCTAssertThrowsError(try crypto.open(f, vaultID: vault, key: key))
        }
    }

    func testMalformedHeadersRejected() throws {
        let key = SymmetricKey(size: .bits256)
        let good = try crypto.seal(plain, header: header(), vaultID: vault, key: key)
        var badMagic = good; badMagic[0] = 0x00
        XCTAssertThrowsError(try crypto.open(badMagic, vaultID: vault, key: key)) { XCTAssertEqual($0 as? VaultCryptoError, .badFormat) }
        var future = good; future[3] = 9
        XCTAssertThrowsError(try crypto.open(future, vaultID: vault, key: key)) { XCTAssertEqual($0 as? VaultCryptoError, .unsupportedVersion(9)) }
        XCTAssertThrowsError(try crypto.seal(plain, header: header(kind: ""), vaultID: vault, key: key))
        XCTAssertThrowsError(try crypto.seal(plain, header: header(id: String(repeating: "x", count: 129)), vaultID: vault, key: key))
        XCTAssertThrowsError(try crypto.seal(plain, header: header(kind: String(repeating: "k", count: 65)), vaultID: vault, key: key))
        XCTAssertThrowsError(try crypto.open(Data(), vaultID: vault, key: key))
        XCTAssertThrowsError(try crypto.open(Data(repeating: 0xFF, count: 64), vaultID: vault, key: key))
    }

    func testOversizedInputsRejected() throws {
        let key = SymmetricKey(size: .bits256)
        XCTAssertThrowsError(try crypto.seal(Data(count: VaultEnvelope.maxPlaintextBytes + 1), header: header(), vaultID: vault, key: key)) {
            XCTAssertEqual($0 as? VaultCryptoError, .tooLarge)
        }
        XCTAssertThrowsError(try crypto.open(Data(count: VaultEnvelope.maxEnvelopeBytes + 1), vaultID: vault, key: key)) {
            XCTAssertEqual($0 as? VaultCryptoError, .tooLarge)
        }
    }

    func testHeaderPeekNeedsNoKeyButIsNotTrustedUntilOpen() throws {
        let key = SymmetricKey(size: .bits256)
        let env = try crypto.seal(plain, header: header(5, kind: "entry", id: "abc"), vaultID: vault, key: key)
        XCTAssertEqual(try crypto.peekHeader(env), header(5, kind: "entry", id: "abc"))
    }

    /// Known-answer test. The expected bytes come from an independent implementation
    /// (Python `cryptography` AES-GCM) using the same format specification.
    func testKnownAnswerAgainstPythonReference() throws {
        let key = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
        let nonce = try AES.GCM.Nonce(data: Data((0xa0..<0xac).map { UInt8($0) }))
        let env = try crypto.sealInternal(Data("MonLume synthetic marker 123".utf8),
                                          header: VaultRecordHeader(keyVersion: 1, schemaVersion: 1, revision: 7, kind: "card", recordID: "rec-1"),
                                          vaultID: "vault-test", key: key, nonce: nonce)
        let expected = TestSupport.hex("4d4c560100000001000100000000000000070463617264057265632d31a0a1a2a3a4a5a6a7a8a9aaabab77126130a6679f111ce9a76f1fb4b7138c3471e0dc271ebc3f14b551a0cd1c68cccd8c358f05565fc0ea54")
        XCTAssertEqual(env, expected)
        XCTAssertEqual(try crypto.open(expected, vaultID: "vault-test", key: key).plaintext, Data("MonLume synthetic marker 123".utf8))
    }
}
